import AppKit
import SwiftUI
import MonitorCore

struct ProcessGlyph: View {
    var process: ProcessReading
    var body: some View {
        Group {
            if let icon = ProcessIconResolver.shared.image(for: process) {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: process.canTerminate ? "terminal" : "gearshape")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }.frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

struct ProcessDetailView: View {
    @ObservedObject var store: MonitorStore
    var action: (ProcessAction, ProcessReading) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProcessBrowser(store: store, row: processRow)
            if let message = store.actionMessage {
                Label(message, systemImage: store.actionFailed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: 10)).foregroundStyle(store.actionFailed ? Color.orange : Color.green)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("process-action-result")
            }
            if let process = store.selectedProcess {
                inspector(process)
            } else if store.selectedProcessID != nil {
                VStack(alignment: .leading, spacing: 7) {
                    Label("所选进程已退出", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    Text("选择其他进程继续查看。").font(.system(size: 11)).foregroundStyle(.tertiary)
                }.padding(.vertical, 14)
            } else {
                Text("选择一个进程，查看趋势或执行退出操作。").font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 10)
            }
            HStack {
                Text("CPU 按整机归一化 · 内存为 RSS")
                Spacer()
                Button("活动监视器 ↗") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }
                    .buttonStyle(.plain).foregroundStyle(Palette.cpu)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    private func processRow(_ process: ProcessReading) -> some View {
        let selected = store.selectedProcessID == process.identity
        let showPID = store.display.options.sampling.showPID
        return HStack(spacing: 4) {
            Button { store.selectProcess(process) } label: {
                HStack(spacing: 7) {
                    ProcessGlyph(process: process).frame(width: 17)
                    Text(process.name).lineLimit(1).truncationMode(.middle)
                    if !process.canTerminate { Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.tertiary) }
                    Spacer(minLength: selected && process.canTerminate ? 61 : 0)
                    if showPID { Text(String(process.identity.pid)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).frame(width: 45, alignment: .trailing) }
                    Text(process.hasResourceAccess ? Format.percent(process.cpuPercent, decimals: 1) : "—").monospacedDigit().frame(width: 59, alignment: .trailing)
                    Text(process.hasResourceAccess ? Format.bytes(process.residentBytes) : "—").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                .lineLimit(1).font(.system(size: 10)).padding(.vertical, 5).frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help(process.restrictionReason ?? "点击查看进程详情")
                .accessibilityLabel("\(process.name)，PID \(process.identity.pid)，CPU \(process.hasResourceAccess ? Format.percent(process.cpuPercent, decimals: 1) : "不可读取")")

        }
        .overlay(alignment: .trailing) {
            if selected && process.canTerminate { InlineProcessActions(process: process, action: action).padding(.trailing, showPID ? 185 : 133) }
        }
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Palette.cpu.opacity(0.22) : Color.clear))
    }

    private func family(_ process: ProcessReading) -> some View {
        let parent = store.processes.first { $0.id.pid == process.parentPID && $0.id.startTime <= process.id.startTime }
        let children = store.processes.filter { $0.parentPID == process.id.pid && $0.id.startTime >= process.id.startTime }
        return HStack {
            Button {
                if let parent { store.selectProcess(parent) }
            } label: {
                Label(parent.map { "父进程 · " + $0.name } ?? "无可见父进程", systemImage: "arrow.up.left")
                    .lineLimit(1)
            }.buttonStyle(.plain).foregroundStyle(Palette.cpu).disabled(parent == nil)
            Spacer()
            Menu("子进程 · \(children.count)") {
                ForEach(children.sorted { $0.id.pid < $1.id.pid }) { child in
                    Button("\(child.name) · \(child.id.pid)") { store.selectProcess(child) }
                }
            }.fixedSize().disabled(children.isEmpty)
        }.font(.system(size: 11)).controlSize(.small)
    }

    private func inspector(_ process: ProcessReading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionRule()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(process.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("PID \(String(process.identity.pid)) · UID \(String(process.identity.uid))").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                if process.canTerminate { InlineProcessActions(process: process, action: action) }
                StatPair(label: "CPU", value: process.hasResourceAccess ? Format.percent(process.cpuPercent, decimals: 1) : "—", color: Palette.cpu).frame(width: 62)
                StatPair(label: "内存", value: process.hasResourceAccess ? Format.bytes(process.residentBytes) : "—", color: Palette.memory).frame(width: 80)
            }
            let energy = store.processEnergy[process.identity]
            KeyValueRow(label: "GPU 时间占比", value: energy?.gpuPercent.map { Format.percent($0, decimals: 1) } ?? "—")
            KeyValueRow(label: "估算功率 · CPU + 可归属 GPU", value: energy?.watts.map { String(format: "%.3f W", $0) } ?? "—")
            family(process)
            if let read = process.diskRead, let written = process.diskWritten, let footprint = process.footprint {
                KeyValueRow(label: "物理内存占用", value: Format.bytes(footprint))
                KeyValueRow(label: "进程累计读 / 写", value: Format.bytes(read) + " / " + Format.bytes(written))
            }
            if let threads = process.threads, let running = process.runningThreads, let parent = process.parentPID {
                KeyValueRow(label: "父进程 PID · \(parent)", value: "线程 \(threads) · 运行中 \(running)")
            }
            HStack(spacing: 15) {
                Sparkline(values: store.selectedCPUHistory, maximum: nil).frame(height: 29)
                Sparkline(values: store.selectedMemoryHistory, color: Palette.memory, maximum: nil).frame(height: 29)
            }.accessibilityLabel("所选进程的 CPU 与内存趋势")
            if let reason = process.restrictionReason { Text(reason).font(.system(size: 9)).foregroundStyle(.secondary) }
            DisclosureGroup("可执行文件路径") {
                Text(process.executablePath.isEmpty ? "不可读取" : process.executablePath).font(.system(size: 9, design: .monospaced))
                    .textSelection(.enabled).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct InlineProcessActions: View {
    let process: ProcessReading
    let action: (ProcessAction, ProcessReading) -> Void

    var body: some View {
        let canQuit = NSRunningApplication(processIdentifier: process.id.pid) != nil
        return HStack(spacing: 1) {
            Button(canQuit ? "退出" : "结束…") {
                action(canQuit ? .quit : .terminate, process)
            }
            .buttonStyle(.plain).font(.system(size: 10, weight: .medium))
            .frame(width: 34, height: 20)
            .accessibilityLabel((canQuit ? "退出 " : "结束 ") + process.name)
            Menu {
                Button("正常退出") { action(.quit, process) }.disabled(!canQuit)
                Button("结束进程…") { action(.terminate, process) }
                Divider()
                Button("强制终止…", role: .destructive) { action(.forceKill, process) }
            } label: { Image(systemName: "chevron.down").font(.system(size: 9)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("其他退出方式")
        }
        .foregroundStyle(.primary).padding(.horizontal, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.1)))
        .accessibilityIdentifier("process-inline-actions")
    }

}
