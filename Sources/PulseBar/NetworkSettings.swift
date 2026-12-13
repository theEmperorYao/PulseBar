import Foundation
import SystemConfiguration

/// PAC URLs and proxy credentials can contain secrets. Only show host and port.
struct NetworkSettings: Equatable, Sendable {
    var gateway: String?
    var dns = [String]()
    var http: String?
    var https: String?
    var socks: String?
    var pac = false
    var discovery = false

    static func read() -> Self {
        guard let store = SCDynamicStoreCreate(nil, "PulseBar.Network" as CFString, nil, nil) else { return Self() }
        func state(_ key: String) -> [String: Any] {
            SCDynamicStoreCopyValue(store, ("State:/Network/Global/" + key) as CFString) as? [String: Any] ?? [:]
        }
        var result = Self(proxies: SCDynamicStoreCopyProxies(store) as? [String: Any] ?? [:])
        result.gateway = (state("IPv4")["Router"] ?? state("IPv6")["Router"]) as? String
        result.dns = state("DNS")["ServerAddresses"] as? [String] ?? []
        return result
    }

    init(proxies: [String: Any] = [:]) {
        func enabled(_ key: String) -> Bool { (proxies[key] as? NSNumber)?.boolValue == true }
        func endpoint(_ name: String) -> String? {
            guard enabled(name + "Enable"), let host = proxies[name + "Proxy"] as? String,
                  !host.isEmpty, host.rangeOfCharacter(from: CharacterSet(charactersIn: "@/\\?#").union(.whitespacesAndNewlines)) == nil,
                  let port = proxies[name + "Port"] as? Int, (1...65535).contains(port) else { return nil }
            return (host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host) + ":\(port)"
        }
        http = endpoint("HTTP")
        https = endpoint("HTTPS")
        socks = endpoint("SOCKS")
        pac = enabled("ProxyAutoConfigEnable")
        discovery = enabled("ProxyAutoDiscoveryEnable")
    }
}
