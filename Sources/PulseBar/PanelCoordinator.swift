import AppKit
import SwiftUI
import MonitorCore

final class MonitorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class OverviewTrackingEffect: NSVisualEffectView {
    var trackPointer: ((NSEvent, Bool) -> Void)?
    private let highlight = CALayer()

    // Track the pointer independently of SwiftUI's detail layout and telemetry.
    func highlightRow(_ rect: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard var rect else { highlight.isHidden = true; return }
        if highlight.superlayer == nil {
            highlight.cornerRadius = 10
            highlight.backgroundColor = NSColor.labelColor.withAlphaComponent(0.075).cgColor
            highlight.zPosition = 1
            layer?.addSublayer(highlight)
        }
        if !isFlipped { rect.origin.y = bounds.height - rect.maxY }
        highlight.frame = rect
        highlight.isHidden = false
    }

    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // inVisibleRect follows bounds automatically. Replacing the area on every live
        // SwiftUI layout generated spurious exit/enter events and restarted hover work.
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }
    override func mouseMoved(with event: NSEvent) { trackPointer?(event, true) }
    override func mouseEntered(with event: NSEvent) { trackPointer?(event, true) }
    override func mouseExited(with event: NSEvent) { trackPointer?(event, false) }
}

@MainActor final class PanelCoordinator {
    let store: MonitorStore
    let statusItem: NSStatusItem
    private var overview: MonitorPanel!
    private var detail: MonitorPanel!
    private var sectionFrames: [MonitorSection: CGRect] = [:]
    private var lastHoverPoint: CGPoint?
    private var hoverWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var overOverview = false
    private var overDetail = false
    private var interacting = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private let controller = ProcessController()
    private var scrollPolicy = ScrollSwitchPolicy()
    private var hoverPolicy = OverviewHoverPolicy<MonitorSection>()
    // Window-modal SwiftUI alerts have their own event window. AppKit only
    // sets modalWindow for an app-modal session, not these attached sheets.
    private var presentingSheet: Bool {
        detail.attachedSheet != nil || overview.attachedSheet != nil
    }
    private var modalInteraction: Bool { interacting || presentingSheet || NSApp.modalWindow != nil }
    var showMenu: (() -> Void)?
    var showSettings: (() -> Void)?
    var showFanSettings: (() -> Void)?

    init(store: MonitorStore, statusItem: NSStatusItem) {
        self.store = store; self.statusItem = statusItem
        let height = min(600, (NSScreen.main?.visibleFrame.height ?? 900) - 24)
        overview = panel(title: "PulseBar · 系统概览", size: NSSize(width: store.panelWidth, height: store.overviewHeight))
        detail = panel(title: "PulseBar · 详情", size: NSSize(width: 440, height: height))
        overview.acceptsMouseMovedEvents = true
        // Process links and preference changes can navigate without showDetail.
        store.onSectionChanged = { [weak self] section in
            guard let self, self.detail.isVisible else { return }
            self.loadDetail(section)
        }
        store.onVolumesChanged = { [weak self] in self?.resizeOverview() }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel, .mouseMoved]) { [weak self] event in
            guard let self, !self.modalInteraction, event.window?.sheetParent == nil else { return event }
            if event.type == .mouseMoved {
                self.trackOverviewPointer(event, inside: event.window === self.overview)
                return event
            }
            if event.type == .scrollWheel { return self.handleScroll(event) ? nil : event }
            if event.type == .keyDown {
                if self.store.settingsVisible, event.window !== self.overview, event.window !== self.detail {
                    if event.keyCode == 53 || (event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "w") {
                        event.window?.performClose(nil)
                        return nil
                    }
                    return event
                }
                if event.keyCode == 53 { self.hideAll(); return nil }
                if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" { self.hideAll(); return nil }
                if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "p" { self.store.isPinned.toggle(); return nil }
            } else if event.window !== self.overview && event.window !== self.detail && event.window !== self.statusItem.button?.window {
                self.hideUnlessPinned()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hideUnlessPinned() }
        }
    }

    private var unloadWork: DispatchWorkItem?
    private var overviewLoaded = false
    // Only the current host belongs to the window. Cache at most one per standard
    // section until the existing close grace period expires.
    private var detailHosts: [MonitorSection: NSView] = [:]
    private var displayedSection: MonitorSection?

    private func loadOverview() {
        overviewLoaded = true
        install(OverviewView(store: store,
                             toggleMachine: { [weak self] in
                                 guard let self else { return }
                                 self.store.machineExpanded.toggle()
                                 self.resizeOverview()
                             },
                             hover: { [weak self] in self?.hover($0) },
                             enter: { [weak self] in self?.pointer($0, overview: true) },
                             click: { [weak self] in self?.showDetail($0, focus: true) },
                             frames: { [weak self] frames in
                                 guard let self else { return }
                                 self.sectionFrames = frames
                                 if let section = self.hoverPolicy.pending?.section { self.highlight(section) }
                             },
                             menu: { [weak self] in self?.cancelHover(); self?.showMenu?() },
                             settings: { [weak self] in self?.showSettings?() }), in: overview)
    }

    private func loadDetail(_ section: MonitorSection) {
        guard displayedSection != section else { return }
        if let previous = displayedSection {
            detailHosts[previous]?.removeFromSuperview()
            if previous == .developer { detailHosts.removeValue(forKey: previous) }
        }
        displayedSection = section
        if let host = detailHosts[section], let root = detail.contentView {
            root.addSubview(host)
            return
        }
        let view = DetailView(store: store, fixedSection: section, editFans: { [weak self] in self?.showFanSettings?() },
                              enter: { [weak self] in self?.pointer($0, overview: false) },
                              close: { [weak self] in self?.hideAll() },
                              action: { [weak self] in self?.perform($0, process: $1) })
        detailHosts[section] = install(view, in: detail)
    }

    func toggle() {
        if overview.isVisible { hideAll() }
        else { showOverview() }
    }

    // A direct sensor click opens a standalone panel. Only an outside click,
    // Escape or a second click dismisses it, never a pointer leaving a slider.
    func toggleSensors() {
        guard !modalInteraction else { return }
        if store.directSensors && detail.isVisible { hideAll(); return }
        if overview.isVisible { hideAll() }
        unloadWork?.cancel()
        hoverWork?.cancel()
        hideWork?.cancel()
        store.directSensors = true
        store.activeSection = .system
        loadDetail(.system)
        store.panelState = .detail
        positionDetail()
        detail.makeKeyAndOrderFront(nil)
    }

    func resizeOverview() {
        let screen = statusItem.button?.window?.screen ?? overview.screen ?? NSScreen.main
        let available = (screen?.visibleFrame.height ?? 900) - 24
        let height = store.overviewHeight
        let size = NSSize(width: store.panelWidth, height: min(available, height))
        let overflow = height > available
        if store.overviewOverflows != overflow { store.overviewOverflows = overflow }
        guard overview.frame.size != size else { return }
        cancelHover()
        var rect = overview.frame
        rect.origin.y = rect.maxY - size.height
        rect.size = size
        if let screen { rect.origin.x = min(rect.origin.x, screen.visibleFrame.maxX - size.width - 12) }
        overview.setFrame(rect, display: overview.isVisible)
        if detail.isVisible { positionDetail() }
    }

    func showOverview() {
        if store.directSensors { hideAll() }
        unloadWork?.cancel()
        unloadWork = nil
        resizeOverview()
        if !overviewLoaded { loadOverview() }
        hideWork?.cancel()
        let screen = statusItem.button?.window?.screen ?? NSScreen.main!
        let visible = screen.visibleFrame
        let anchor = statusItem.button?.window?.frame ?? NSRect(x: visible.maxX - 160, y: visible.maxY, width: 0, height: 0)
        let x = min(max(anchor.midX - overview.frame.width / 2, visible.minX + 12), visible.maxX - overview.frame.width - 12)
        let origin = NSPoint(x: x, y: visible.maxY - overview.frame.height - 8)
        if overview.frame.origin != origin {
            overview.setFrameOrigin(origin)
            if detail.isVisible { positionDetail() }
        }
        if !overview.isVisible {
            store.panelState = .overview
            overview.orderFrontRegardless()
        }
    }

    func showDetail(_ section: MonitorSection, focus: Bool) {
        guard store.visibleSections.contains(section) else { return }
        hoverWork?.cancel(); hideWork?.cancel()
        if !overview.isVisible { showOverview() }
        if store.activeSection != section { store.activeSection = section }
        // Navigating replaces content in place. Window geometry and ordering only change
        // when the panel is first presented, not at every wheel/hover event.
        if !detail.isVisible {
            loadDetail(section)
            store.panelState = .detail
            positionDetail()
            detail.orderFrontRegardless()
        }
        if focus {
            if !detail.isKeyWindow { detail.makeKeyAndOrderFront(nil) }
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    func hideAll() {
        guard !interacting, !presentingSheet else { return }
        hoverWork?.cancel(); hideWork?.cancel()
        highlight(nil)
        detail.orderOut(nil); overview.orderOut(nil)
        store.directSensors = false
        store.panelState = .hidden
        store.hoveredVolumeID = nil
        store.isPinned = false
        store.machineExpanded = false
        overDetail = false; overOverview = false
        lastHoverPoint = nil
        hoverPolicy.leave()
        scheduleUnload()
    }

    func scheduleUnload(after delay: TimeInterval = 3) {
        unloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.overview.isVisible, !self.detail.isVisible else { return }
            self.detail.contentView = nil
            self.overview.contentView = nil
            self.displayedSection = nil
            self.detailHosts.removeAll()
            self.overviewLoaded = false
            self.sectionFrames.removeAll()
            ProcessIconResolver.shared.clear()
            guard !self.store.settingsVisible else { return }
            self.store.releaseProcessLists()
            // Wait for AppKit's autorelease pool before returning unused pages.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4) {
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
        unloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func hideUnlessPinned() { if (overview.isVisible || detail.isVisible) && !store.isPinned && !modalInteraction { hideAll() } }

    private func positionDetail() {
        if store.directSensors {
            let anchor = statusItem.button?.window
            let screen = (anchor?.screen ?? NSScreen.main!).visibleFrame
            let center = anchor?.frame.midX ?? screen.midX
            let x = max(screen.minX + 8, min(center - detail.frame.width / 2, screen.maxX - detail.frame.width - 8))
            detail.setFrameOrigin(NSPoint(x: x, y: screen.maxY - detail.frame.height - 8))
            return
        }
        let visible = (overview.screen ?? NSScreen.main!).visibleFrame
        let right = overview.frame.maxX + 10
        let x = right + detail.frame.width <= visible.maxX - 8 ? right : max(visible.minX + 8, overview.frame.minX - detail.frame.width - 10)
        // Stable top alignment avoids moving the entire NSPanel while content scrolls.
        let y = max(visible.minY + 8, visible.maxY - detail.frame.height - 8)
        let origin = NSPoint(x: x, y: y)
        if detail.frame.origin != origin { detail.setFrameOrigin(origin) }
    }

    private func hover(_ section: MonitorSection) {
        guard !modalInteraction, overview.isVisible else { cancelHover(); return }
        let point = overviewPoint()
        // SwiftUI row callbacks are a fallback; the real pointer and measured row frames win.
        guard self.section(at: point) == section else { return }
        updateHover(at: point)
    }

    private func overviewPoint() -> CGPoint {
        let native = overview.convertPoint(fromScreen: NSEvent.mouseLocation)
        return CGPoint(x: native.x, y: overview.frame.height - native.y)
    }

    private func section(at point: CGPoint) -> MonitorSection? {
        store.visibleSections.first { sectionFrames[$0]?.contains(point) == true }
    }

    private func highlight(_ section: MonitorSection?) {
        (overview.contentView as? OverviewTrackingEffect)?.highlightRow(section.flatMap { sectionFrames[$0] })
    }

    private func cancelHover() {
        highlight(nil)
        hoverWork?.cancel(); hoverWork = nil
        lastHoverPoint = nil
        hoverPolicy.suppressUntilMovement(at: overview.isVisible ? overviewPoint() : nil)
    }

    private func trackOverviewPointer(_ event: NSEvent, inside: Bool) {
        guard overview.isVisible else { return }
        let point = overviewPoint()
        let actuallyInside = inside && CGRect(origin: .zero, size: overview.frame.size).contains(point)
        pointer(actuallyInside, overview: true)
        if actuallyInside { updateHover(at: point) }
    }

    private func updateHover(at point: CGPoint) {
        hideWork?.cancel()
        guard store.style.hover else { cancelHover(); return }
        let previous = lastHoverPoint
        lastHoverPoint = point
        let prior = hoverPolicy.pending
        let ticket = hoverPolicy.update(section: section(at: point), location: point, interacting: modalInteraction)
        if prior != hoverPolicy.pending { highlight(hoverPolicy.pending?.section) }
        guard let ticket else {
            if hoverPolicy.pending == nil { hoverWork?.cancel(); hoverWork = nil }
            return
        }
        hoverWork?.cancel()
        if detail.isVisible && store.activeSection == ticket.section { return }
        let edge: CGFloat = detail.frame.midX < overview.frame.midX ? 0 : overview.frame.width
        let delay = OverviewHoverPolicy<MonitorSection>.crossingDelay(from: previous, to: point,
                                                                    edge: detail.isVisible ? edge : nil)
        scheduleHover(ticket, from: point, delay: delay)
    }

    private func scheduleHover(_ ticket: OverviewHoverPolicy<MonitorSection>.Ticket, from point: CGPoint, delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.modalInteraction, self.store.style.hover, self.overview.isVisible, self.hoverPolicy.isCurrent(ticket) else { return }
            let current = self.overviewPoint()
            guard self.section(at: current) == ticket.section else {
                self.updateHover(at: current)
                return
            }
            // Skip expensive intermediate inspectors during a fast vertical sweep.
            if OverviewHoverPolicy<MonitorSection>.isSweeping(from: point, to: current, delay: delay) {
                self.scheduleHover(ticket, from: current, delay: delay)
                return
            }
            self.showDetail(ticket.section, focus: false)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleScroll(_ event: NSEvent) -> Bool {
        if store.directSensors { return false }
        let inOverview = event.window === overview
        if inOverview && (store.overviewOverflows || !store.style.wheel) { return false }
        let inHeader = event.window === detail && detail.frame.height - event.locationInWindow.y <= 116
        guard inOverview || inHeader else { return false }
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return false }
        let phase = event.phase
        guard let step = scrollPolicy.consume(delta: -Double(event.scrollingDeltaY),
                                               precise: event.hasPreciseScrollingDeltas,
                                               began: phase.contains(.began),
                                               ended: phase.contains(.ended) || phase.contains(.cancelled),
                                               momentum: !event.momentumPhase.isEmpty,
                                               at: event.timestamp) else { return true }
        cancelHover()
        // Do not animate a transaction containing the whole live dashboard/list tree.
        if inHeader && store.activeSection == .developer {
            let tabs = store.developerTabs
            guard !tabs.isEmpty else { return true }
            let index = tabs.firstIndex(of: store.developerTab) ?? 0
            store.developerTab = tabs[min(tabs.count - 1, max(0, index + step))]
        } else if inHeader && store.activeSection == .network {
            let tabs = NetworkTab.allCases
            let index = tabs.firstIndex(of: store.networkTab) ?? 0
            let next = tabs[min(tabs.count - 1, max(0, index + step))]
            if store.networkTab != next { store.networkTab = next }
        } else if inHeader && store.activeSection == .cpu {
            let tabs = CPUTab.allCases
            let index = tabs.firstIndex(of: store.cpuTab) ?? 0
            let next = tabs[min(tabs.count - 1, max(0, index + step))]
            if store.cpuTab != next { store.cpuTab = next }
        } else {
            let sections = store.visibleSections
            let index = sections.firstIndex(of: store.activeSection) ?? 0
            let next = sections[min(sections.count - 1, max(0, index + step))]
            if next == .disk { store.hoveredVolumeID = nil }
            showDetail(next, focus: false)
        }
        return true
    }

    static func shouldCollapseDetail(mouse: CGPoint, overview: CGRect, detail: CGRect, editing: Bool) -> Bool {
        !editing && !overview.contains(mouse) && !detail.contains(mouse)
    }

    func pointer(_ inside: Bool, overview isOverview: Bool) {
        let previous = isOverview ? overOverview : overDetail
        guard previous != inside else { return }
        if isOverview { overOverview = inside } else { overDetail = inside }
        if isOverview && !inside { highlight(nil); lastHoverPoint = nil; hoverWork?.cancel(); hoverPolicy.leave() }
        hideWork?.cancel()
        if !inside && !modalInteraction {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.overview.isVisible, !self.overOverview, !self.overDetail, !self.store.isPinned, !self.modalInteraction else { return }
                // SwiftUI hover can end while typing or refreshing the results.
                // Recheck the actual pointer before committing the delayed close.
                guard self.detail.isVisible, Self.shouldCollapseDetail(
                    mouse: NSEvent.mouseLocation, overview: self.overview.frame, detail: self.detail.frame,
                    editing: (self.detail.firstResponder as? NSTextView)?.isFieldEditor == true
                ) else { return }
                self.detail.orderOut(nil)
                self.store.panelState = .overview
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
        }
    }

    private func perform(_ action: ProcessAction, process: ProcessReading) {
        cancelHover()
        interacting = true
        defer { interacting = false }
        if action != .quit {
            let alert = NSAlert()
            alert.alertStyle = action == .forceKill ? .critical : .warning
            alert.messageText = action == .forceKill ? "强制终止 \(process.name)？" : "结束 \(process.name)？"
            alert.informativeText = "PID \(process.identity.pid)\n" + (action == .forceKill ? "强制终止会立即结束进程，未保存的内容可能丢失。" : "将向进程发送结束请求，进程可能自行处理或忽略此请求。")
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: action == .forceKill ? "强制终止" : "结束进程")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            try controller.perform(action, on: process.identity)
            store.actionFailed = false
            store.actionMessage = action == .quit ? "已向 \(process.name) 请求正常退出。" : action == .forceKill ? "已向 \(process.name) 发送强制终止信号。" : "已向 \(process.name) 发送结束请求。"
        } catch {
            store.actionFailed = true
            store.actionMessage = error.localizedDescription
        }
        detail.makeKeyAndOrderFront(nil)
    }

    private func panel(title: String, size: NSSize) -> MonitorPanel {
        let window = MonitorPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.title = title
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = false
        window.animationBehavior = .none
        return window
    }

    @discardableResult private func install<Content: View>(_ view: Content, in window: NSWindow) -> NSView {
        let effect: NSVisualEffectView
        if window === overview {
            let tracking = OverviewTrackingEffect(frame: NSRect(origin: .zero, size: window.frame.size))
            tracking.trackPointer = { [weak self] event, inside in self?.trackOverviewPointer(event, inside: inside) }
            effect = tracking
        } else if let root = window.contentView as? NSVisualEffectView {
            effect = root
        } else { effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: window.frame.size)) }
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 15
        effect.layer?.masksToBounds = true
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor).opacity(0.74))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.5)))
        // Panel geometry is owned by AppKit. Avoid probing the entire dashboard
        // at minimum, ideal and maximum sizes on every section change.
        host.sizingOptions = []
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        if window.contentView !== effect { window.contentView = effect }
        return host
    }
}
