import Foundation

enum IPProvider: String, CaseIterable, Sendable {
    case ipinfo = "IPinfo", ipwho = "IPWho.is", ipapi = "ipapi.co", ipify = "ipify"

    var url: URL {
        switch self {
        case .ipinfo: return URL(string: "https://ipinfo.io/json")!
        case .ipwho: return URL(string: "https://ipwho.is/")!
        case .ipapi: return URL(string: "https://ipapi.co/json/")!
        case .ipify: return URL(string: "https://api64.ipify.org?format=json")!
        }
    }
}

struct IPLimit: Error {
    let until: Date

    init(retryAfter: String?, now: Date = Date()) {
        let value = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let seconds = UInt32(value) {
            until = now.addingTimeInterval(max(1, Double(seconds)))
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value), date > now { until = date }
            else { until = now.addingTimeInterval(1800) }
        }
    }
}

/// Scope address data to the current route. Rate limits survive route changes,
/// so switching Wi-Fi or toggling auto lookup never causes a retry storm.
@MainActor final class PublicIPResolver {
    typealias Fetch = (IPProvider, Bool) async throws -> PublicIPInfo
    private let fetch: Fetch
    private let now: () -> Date
    private var limits: [Bool: [IPProvider: Date]] = [:]
    private var cache: [Bool: (value: PublicIPInfo, time: Date)] = [:]
    private var generation = 0

    init(now: @escaping () -> Date = Date.init, fetch: @escaping Fetch = NetworkProbe.lookup) {
        self.fetch = fetch
        self.now = now
    }

    func invalidate() {
        generation += 1
        cache.removeAll()
    }

    func limited(direct: Bool) -> [(IPProvider, Date)] {
        let time = now()
        return IPProvider.allCases.compactMap { source in
            guard let until = limits[direct]?[source], until > time else { return nil }
            return (source, until)
        }
    }

    func lookup(direct: Bool) async throws -> PublicIPInfo {
        try Task.checkCancellation()
        let token = generation
        if let entry = cache[direct], (0..<60).contains(now().timeIntervalSince(entry.time)) {
            return entry.value
        }
        for provider in IPProvider.allCases {
            try Task.checkCancellation()
            guard generation == token else { throw CancellationError() }
            if let until = limits[direct]?[provider], until > now() { continue }
            do {
                var value = try await fetch(provider, direct)
                try Task.checkCancellation()
                guard generation == token else { throw CancellationError() }
                value.provider = provider
                value.observed = now()
                cache[direct] = (value, value.observed)
                return value
            } catch let limit as IPLimit {
                limits[direct, default: [:]][provider] = limit.until
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where [.cancelled, .notConnectedToInternet, .networkConnectionLost].contains(error.code) {
                throw error
            } catch {
                // No valid response from this source. Never combine metadata from different IPs.
                continue
            }
        }
        throw URLError(.badServerResponse)
    }
}
