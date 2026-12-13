import Foundation
import ProcessBridge

public enum ProcessSearch: Equatable, Sendable {
    case text, application(String), port(UInt16), invalidPort

    public init(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.lowercased().hasPrefix("app:") {
            self = .application(String(query.dropFirst(4)).trimmingCharacters(in: .whitespaces))
        } else if query.lowercased().hasPrefix("port:") {
            let number = query.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard number.allSatisfy(\.isNumber), let port = UInt16(number), port > 0 else {
                self = .invalidPort
                return
            }
            self = .port(port)
        } else { self = .text }
    }

    /// Query the current user only, without fetching remote addresses or opening connections.
    public static func owners(of port: UInt16, among processes: [ProcessReading]) async throws -> Set<ProcessIdentity> {
        var result = Set<ProcessIdentity>()
        let uid = geteuid()
        for process in processes where process.identity.uid == uid {
            try Task.checkCancellation()
            let id = process.identity
            if pb_owns_local_port(id.pid, id.startTime, id.uid, port) != 0 { result.insert(id) }
        }
        return result
    }
}

public struct ProcessApplication: Hashable, Sendable {
    public let path: String
    public let uid: UInt32
    public var name: String { String((path.split(separator: "/").last ?? "").dropLast(4)) }

    public init?(_ process: ProcessReading) {
        let path = process.executablePath
        guard path.first == "/", let suffix = path.range(of: ".app/", options: .caseInsensitive) else { return nil }
        self.path = String(path[..<suffix.upperBound].dropLast())
        uid = process.identity.uid
    }
}
