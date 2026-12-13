import CFNetwork
import Darwin
import Foundation

struct PublicIPInfo: Equatable, Sendable {
    let ip: String
    let region, isp, asn: String?

    var provider: IPProvider = .ipinfo
    var observed = Date()

    static func parse(_ data: Data, from provider: IPProvider = .ipinfo) throws -> Self {
        struct Payload: Decodable {
            let ip: String
            struct Connection: Decodable {
                let asn: UInt32?
                let isp, org: String?
            }
            let country, country_code, region, city, org, asn: String?
            let success, error: Bool?
            let connection: Connection?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.success != false, payload.error != true else { throw URLError(.badServerResponse) }
        let ip = payload.ip
        var address = in6_addr()
        guard !ip.utf8.contains(0), inet_pton(AF_INET, ip, &address) == 1 ||
                inet_pton(AF_INET6, ip, &address) == 1 else { throw URLError(.cannotParseResponse) }

        func clean(_ field: String?) -> String? {
            guard let text = field?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  text.count <= 160, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return text
        }
        let country = clean(payload.country_code ?? payload.country).map { Locale(identifier: "zh_CN").localizedString(forRegionCode: $0) ?? $0 }
        var places: [String] = []
        for place in [country, clean(payload.region), clean(payload.city)].compactMap({ $0 }) {
            if !places.contains(place) { places.append(place) }
        }
        let org = clean(payload.connection?.isp) ?? clean(payload.connection?.org) ?? clean(payload.org)
        let fields = org?.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }) ?? []
        let registered = payload.connection?.asn.map { "AS" + String($0) } ?? clean(payload.asn)
        let asn = (registered.map { Substring($0) } ?? fields.first).flatMap { field -> String? in
            guard field.hasPrefix("AS"), UInt32(field.dropFirst(2)) != nil else { return nil }
            return String(field)
        }
        let isp = asn == nil || registered != nil ? org : fields.dropFirst().first.flatMap { clean(String($0)) }
        return Self(ip: ip, region: places.isEmpty ? nil : places.joined(separator: " · "), isp: isp, asn: asn, provider: provider)
    }
}

/// Every request is explicitly initiated by the network panel. No cookies, disk cache or redirects.
enum NetworkProbe {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func configuration(direct: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // This disables explicit application proxies only. VPNs and transparent relays can still apply.
        if direct {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
                kCFNetworkProxiesSOCKSEnable as String: 0,
                kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
                kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0
            ]
        }
        return config
    }

    private static func fetch(_ url: URL, direct: Bool, limit: Int) async throws -> (Data, Double) {
        try Task.checkCancellation()
        let session = URLSession(configuration: configuration(direct: direct), delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let start = ContinuousClock.now
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 { throw IPLimit(retryAfter: http.value(forHTTPHeaderField: "Retry-After")) }
        guard http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard http.expectedContentLength <= Int64(limit) else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        let elapsed = start.duration(to: .now).components
        try Task.checkCancellation()
        return (data, Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
    }

    static func lookup(provider: IPProvider, direct: Bool) async throws -> PublicIPInfo {
        let (data, _) = try await fetch(provider.url, direct: direct, limit: 16384)
        return try PublicIPInfo.parse(data, from: provider)
    }

    static func isSuccessPage(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.range(of: #"<body>\s*Success\s*</body>"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Total time to download a small, known HTTPS response through the default system path.
    static func latency() async throws -> Double {
        let url = URL(string: "https://www.apple.com/library/test/success.html")!
        let (data, ms) = try await fetch(url, direct: false, limit: 4096)
        guard isSuccessPage(data) else { throw URLError(.badServerResponse) }
        return ms
    }
}

struct NetworkQuality: Sendable {
    private(set) var samples: [Double?] = []
    var latest: Double? { samples.last ?? nil }
    var average: Double? {
        let values = samples.compactMap { $0 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
    /// Mean absolute difference between adjacent successful requests. Failures break a pair.
    var jitter: Double? {
        var total = 0.0, count = 0
        for (a, b) in zip(samples, samples.dropFirst()) {
            guard let a, let b else { continue }
            total += abs(a - b)
            count += 1
        }
        return count == 0 ? nil : total / Double(count)
    }
    var failurePercent: Double? {
        guard !samples.isEmpty else { return nil }
        return 100 * Double(samples.filter { $0 == nil }.count) / Double(samples.count)
    }
    mutating func append(_ milliseconds: Double?) {
        samples.append(milliseconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
        if samples.count > 60 { samples.removeFirst() }
    }
}
