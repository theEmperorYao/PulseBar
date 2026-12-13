import Foundation
import ProcessBridge

public struct LocalBinding: Hashable, Sendable {
    public let port: UInt16
    public let transport: String
    public var key: String { "\(transport):\(port)" }
    let loopback: UInt8
    public var localURL: URL? {
        guard transport == "TCP", loopback != 0 else { return nil }
        let host = loopback == 6 ? "[::1]" : "127.0.0.1"
        let scheme = [443, 8443].contains(port) ? "https" : "http"
        return URL(string: "\(scheme)://\(host):\(port)/")
    }
}

public struct LocalService: Sendable {
    public let id: ProcessIdentity
    public let bindings: [LocalBinding]
    public let directory: String?
    public let title: String
}

public enum DeveloperServices {
    public static let favoritesKey = "PulseBar.developer.favoritePorts"

    public static func bindings(_ process: ProcessReading) -> [LocalBinding] {
        var count = 0
        let id = process.identity
        guard let rows = pb_copy_local_bindings(id.pid, id.startTime, id.uid, &count) else { return [] }
        defer { pb_free_local_bindings(rows) }
        var unique = [String: LocalBinding]()
        for row in UnsafeBufferPointer(start: rows, count: count) {
            let item = LocalBinding(port: row.port, transport: row.udp == 0 ? "TCP" : "UDP", loopback: row.loopback_family)
            if unique[item.key] == nil || row.loopback_family == 4 || unique[item.key]?.loopback == 0 {
                unique[item.key] = item
            }
        }
        return unique.values.sorted { ($0.port, $0.transport) < ($1.port, $1.transport) }
    }

    private static let known = [
        "java": "Java", "node": "Node.js", "deno": "Deno", "bun": "Bun", "ruby": "Ruby",
        "php": "PHP", "mysqld": "MySQL", "mariadbd": "MariaDB", "redis-server": "Redis",
        "postgres": "PostgreSQL", "mongod": "MongoDB", "nginx": "Nginx", "httpd": "Apache",
        "caddy": "Caddy", "kubectl": "kubectl", "uvicorn": "Uvicorn", "dotnet": ".NET",
        "vite": "Vite", "next-server": "Next.js", "go": "Go", "ollama": "Ollama"
    ]

    static func runtime(_ name: String) -> String? {
        let key = name.lowercased()
        if key.hasPrefix("python"), key.dropFirst(6).allSatisfy({ $0.isNumber || $0 == "." }) { return "Python" }
        if key.hasPrefix("next-server ") { return "Next.js" }
        return known[key]
    }

    private static func directory(_ id: ProcessIdentity) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard pb_local_cwd(id.pid, id.startTime, id.uid, &buf, buf.count) != 0 else { return nil }
        let path = String(cString: buf)
        return path.hasPrefix("/") && path != "/" ? path : nil
    }

    // Called only from a visible developer tab. No environment or argument collection.
    public static func scan(_ processes: [ProcessReading], portsOnly: Bool) async throws -> [LocalService] {
        var result = [LocalService]()
        for process in processes where process.id.uid == geteuid() {
            try Task.checkCancellation()
            let endpoints = bindings(process)
            let kind = runtime(process.name) ?? runtime((process.executablePath as NSString).lastPathComponent)
            guard !endpoints.isEmpty || (!portsOnly && kind != nil) else { continue }
            let path = directory(process.id)
            var title = kind ?? process.name
            if let kind, let path, path != NSHomeDirectory(),
               ["Java", "Node.js", "Python", "Ruby", "Bun", "Deno", "Go", "PHP", "Vite", "Next.js", "Uvicorn", ".NET"].contains(kind) {
                title = (path as NSString).lastPathComponent + " · " + kind
            }
            result.append(LocalService(id: process.id, bindings: endpoints, directory: path, title: title))
        }
        return result.sorted { $0.id.pid < $1.id.pid }
    }
}
