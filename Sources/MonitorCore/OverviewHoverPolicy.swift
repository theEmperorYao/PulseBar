import Foundation

/// Navigation is independent of window pinning. Only pointer location and modal interaction
/// determine hover selection. A ticket prevents delayed work from opening a previous row.
public struct OverviewHoverPolicy<Section: Hashable> {
    public struct Ticket: Equatable {
        public let section: Section
        fileprivate let revision: UInt64
    }
    public private(set) var pending: Ticket?
    private var revision: UInt64 = 0
    private var hovered: Section?
    private var suppressedLocation: CGPoint?

    public init() {}

    /// Initial opening filters accidental passes; an already open inspector should follow
    /// deliberate row changes within a few display frames instead of waiting another 220ms.
    public static func presentationDelay(detailVisible: Bool) -> TimeInterval {
        detailVisible ? 0.016 : 0.10
    }

    /// Give diagonal movement toward an open inspector time to cross intervening rows.
    /// Coordinates use the overview's top-left origin. Vertical movement stays fast.
    public static func crossingDelay(from origin: CGPoint?, to point: CGPoint, edge: CGFloat?) -> TimeInterval {
        guard let edge else { return presentationDelay(detailVisible: false) }
        let normal = presentationDelay(detailVisible: true)
        guard let origin else { return normal }
        let approach = abs(origin.x - edge) - abs(point.x - edge)
        guard approach >= 6, approach >= abs(point.y - origin.y) * 0.55 else { return normal }
        return 0.12
    }

    /// Ignore small hand movements and preserve the existing diagonal crossing grace period.
    public static func isSweeping(from origin: CGPoint, to point: CGPoint, delay: TimeInterval) -> Bool {
        delay == presentationDelay(detailVisible: true) && abs(point.y - origin.y) >= 560 * delay
    }

    public mutating func update(section: Section?, location: CGPoint, interacting: Bool = false) -> Ticket? {
        guard location.x.isFinite, location.y.isFinite else { cancel(); return nil }
        guard !interacting else { suppressUntilMovement(at: location); return nil }
        if let suppressedLocation {
            guard hypot(location.x - suppressedLocation.x, location.y - suppressedLocation.y) > 1 else { return nil }
            self.suppressedLocation = nil
        }
        guard section != hovered else { return nil }
        revision &+= 1
        hovered = section
        pending = section.map { Ticket(section: $0, revision: revision) }
        return pending
    }

    public func isCurrent(_ ticket: Ticket) -> Bool { pending == ticket }

    public mutating func cancel() {
        revision &+= 1
        hovered = nil
        pending = nil
    }

    /// Scrolling must not be undone by layout/onHover callbacks beneath a stationary pointer.
    public mutating func suppressUntilMovement(at location: CGPoint?) {
        cancel()
        suppressedLocation = location
    }

    public mutating func leave() {
        cancel()
        suppressedLocation = nil
    }
}
