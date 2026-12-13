import SwiftUI

struct PodPanel: View {
    @State private var context = ""
    @State private var items = [String]()
    @State private var usage = [String: String]()
    @State private var message = ""
    @State private var loading = false
    @State private var request = 0
    private let path = ["/opt/homebrew/bin/kubectl","/usr/local/bin/kubectl"].first { FileManager.default.isExecutableFile(atPath: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailLabel(text: "Kubernetes", trailing: "当前命名空间 · 只读")
            HStack {
                Text(context.isEmpty ? "未选择上下文" : context).lineLimit(1).textSelection(.enabled)
                Spacer()
                Button(loading ? "读取中…" : "读取 Pod") { request += 1 }.disabled(loading || context.isEmpty)
            }
            Text(message).foregroundStyle(.secondary)
            ForEach(items, id: \.self) { line in
                let parts = line.split(whereSeparator: \.isWhitespace)
                if let name = parts.first {
                    HStack {
                        Circle().fill(parts.dropFirst().first == "Running" ? Palette.network : .orange).frame(width: 5, height: 5)
                        Text(String(name)).lineLimit(1).truncationMode(.middle).help(String(name))
                        Spacer()
                        Text(parts.dropFirst().joined(separator: " ")).foregroundStyle(.secondary)
                        Text(usage[String(name)] ?? "—").monospacedDigit()
                    }
                }
            }
        }.font(.system(size: 11))
        .task(id: request) {
            guard let path else { message = "未安装 kubectl"; return }
            if request == 0 {
                context = (try? await DeveloperCLI.run(path: path, args: ["config","current-context"])) ?? ""
                message = "点击后才会连接所示集群。CPU 和内存需 Metrics Server。"
                return
            }
            loading = true
            defer { loading = false }
            let args = ["--context=" + context, "--request-timeout=5s"]
            items = []
            usage = [:]
            do {
                let result = try await DeveloperCLI.run(path: path, args: args + ["get","pods","--no-headers","-o","custom-columns=NAME:.metadata.name,PHASE:.status.phase"])
                items = result.components(separatedBy: .newlines).filter { !$0.isEmpty }
                message = items.isEmpty ? "此命名空间没有 Pod" : "Pod · 状态 · CPU / 内存"
                if items.isEmpty { return }
                let top = try await DeveloperCLI.run(path: path, args: args + ["top","pods","--no-headers"])
                for line in top.components(separatedBy: .newlines) {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    if fields.count == 3 { usage[String(fields[0])] = fields.dropFirst().joined(separator: " / ") }
                }
            } catch {
                message = items.isEmpty ? "无法读取 Pod，请检查上下文、连接及权限。" : "资源指标不可用，请检查 Metrics Server 和权限。"
            }
        }
    }
}
