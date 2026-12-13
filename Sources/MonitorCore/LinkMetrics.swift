import CoreWLAN
import Darwin
import Foundation

public struct LinkMetrics: Codable, Sendable {
    public struct Interface: Codable, Sendable, Identifiable {
        public let id: String
        public let download: Double?
        public let upload: Double?
        public let counters: Counters
    }

    public struct Counters: Codable, Sendable {
        public let received: UInt64
        public let sent: UInt64
        public let packetsIn: UInt64
        public let packetsOut: UInt64
        public let errorsIn: UInt64
        public let errorsOut: UInt64
        public let mtu: UInt32
    }

    public struct WiFi: Codable, Sendable {
        public let interface: String
        public let signal: Int?
        public let noise: Int?
        public let transmitMbps: Double?
        public let channel: Int?
        public let widthMHz: Int?
        public let band: String?
    }

    public let interfaces: [Interface]
    public let wifi: WiFi?
    public static let empty = LinkMetrics(interfaces: [], wifi: nil)
}

struct LinkDelta {
    typealias Counters = LinkMetrics.Counters
    private var previous: [String: Counters] = [:]
    private var timestamp: TimeInterval?

    mutating func consume(_ links: [String: Counters], at time: TimeInterval) -> [LinkMetrics.Interface] {
        defer { previous = links; timestamp = time }
        let elapsed = time - (timestamp ?? time)
        return links.map { id, current in
            let old = previous[id]
            func rate(_ counter: KeyPath<Counters, UInt64>) -> Double? {
                guard let old, elapsed > 0, elapsed.isFinite,
                      current[keyPath: counter] >= old[keyPath: counter] else { return nil }
                let result = Double(current[keyPath: counter] - old[keyPath: counter]) / elapsed
                return result.isFinite ? result : nil
            }
            return LinkMetrics.Interface(id: id, download: rate(\.received), upload: rate(\.sent), counters: current)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

/// Called serially by the system sampler. Never sum tunnels with the underlying NIC.
public final class LinkSampler {
    private var delta = LinkDelta()
    private var wifi: LinkMetrics.WiFi?
    private var lastWiFi: TimeInterval = -.infinity

    public init() {}

    public func sample(wifiInterval: TimeInterval = 5) -> LinkMetrics {
        let now = ProcessInfo.processInfo.systemUptime
        let interfaces = delta.consume(Self.counters(), at: now)
        if now - lastWiFi >= wifiInterval {
            wifi = Self.readWiFi()
            lastWiFi = now
        }
        return LinkMetrics(interfaces: interfaces, wifi: wifi)
    }

    private static func readWiFi() -> LinkMetrics.WiFi? {
        // CoreWLAN link metadata only. No location permission, scan, BSSID or SSID.
        guard let radio = CWWiFiClient.shared().interface(), let name = radio.interfaceName,
              radio.powerOn(), radio.serviceActive() else { return nil }
        let channel = radio.wlanChannel()
        let signal = radio.rssiValue()
        let noise = radio.noiseMeasurement()
        let tx = radio.transmitRate()
        guard channel != nil || signal < 0 || tx > 0 else { return nil }
        let width: Int?
        switch channel?.channelWidth {
        case .width20MHz: width = 20
        case .width40MHz: width = 40
        case .width80MHz: width = 80
        case .width160MHz: width = 160
        default: width = nil
        }
        let band: String?
        switch channel?.channelBand {
        case .band2GHz: band = "2.4 GHz"
        case .band5GHz: band = "5 GHz"
        case .band6GHz: band = "6 GHz"
        default: band = nil
        }
        return .init(interface: name, signal: (-127 ..< 0).contains(signal) ? signal : nil,
                     noise: (-127 ..< 0).contains(noise) ? noise : nil,
                     transmitMbps: tx.isFinite && tx > 0 ? tx : nil,
                     channel: channel.flatMap { $0.channelNumber > 0 ? $0.channelNumber : nil },
                     widthMHz: width, band: band)
    }

    private static func counters() -> [String: LinkMetrics.Counters] {
        // NET_RT_IFLIST2 returns all 64-bit counters in one snapshot.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var data = Data(count: length)
        guard data.withUnsafeMutableBytes({ sysctl(&mib, 6, $0.baseAddress, &length, nil, 0) }) == 0,
              length <= data.count else { return [:] }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var result: [String: LinkMetrics.Counters] = [:]
            var offset = 0
            while offset + 4 <= length {
                let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, size <= length - offset else { break }
                defer { offset += size }
                guard bytes[offset + 3] == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let active = IFF_UP | IFF_RUNNING
                guard message.ifm_flags & (active | IFF_LOOPBACK) == active else { continue }
                // RTAX_IFP is the first address when no lower routing slots are present.
                let start = offset + MemoryLayout<if_msghdr2>.size
                let name: String
                if message.ifm_addrs & (2 * RTA_IFP - 1) == RTA_IFP,
                   start + 8 <= offset + size, bytes[start + 1] == AF_LINK,
                   Int(bytes[start]) <= offset + size - start,
                   bytes[start + 5] > 0, Int(bytes[start + 5]) + 8 <= Int(bytes[start]) {
                    name = String(decoding: bytes[(start + 8)..<(start + 8 + Int(bytes[start + 5]))], as: UTF8.self)
                } else {
                    var buffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    guard if_indextoname(UInt32(message.ifm_index), &buffer) != nil else { continue }
                    name = String(cString: buffer)
                }
                let d = message.ifm_data
                result[name] = .init(received: d.ifi_ibytes, sent: d.ifi_obytes,
                    packetsIn: d.ifi_ipackets, packetsOut: d.ifi_opackets,
                    errorsIn: d.ifi_ierrors, errorsOut: d.ifi_oerrors, mtu: d.ifi_mtu)
            }
            return result
        }
    }
}
