import SwiftUI
import CoreLocation
import CoreWLAN
import AppKit

// Only read the network name after explicit permission. Never request coordinates
// or include the name in SystemSnapshot, diagnostics or preferences.
@MainActor private final class WiFiPermission: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published private(set) var status: CLAuthorizationStatus = .notDetermined

    override init() {
        super.init()
        status = manager.authorizationStatus
        manager.delegate = self
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.status = self.manager.authorizationStatus
        }
    }
    func request() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct WiFiNameView: View {
    let interface: String
    @StateObject private var access = WiFiPermission()
    @State private var name: String?

    var body: some View {
        if access.status == .authorizedAlways {
            KeyValueRow(label: "网络名称", value: name ?? "—")
                .task(id: interface) {
                    while !Task.isCancelled {
                        let value = await Task.detached(priority: .utility) { [interface] in
                            CWWiFiClient.shared().interface(withName: interface)?.ssid()
                        }.value
                        if Task.isCancelled { return }
                        name = value
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
        } else {
            HStack {
                Text("网络名称").foregroundStyle(.secondary)
                Spacer()
                Button(access.status == .notDetermined ? "允许定位以显示 Wi-Fi 名称…" : "打开定位服务设置 ↗") {
                    access.request()
                }.buttonStyle(.plain).foregroundStyle(Palette.cpu)
            }.font(.system(size: 11))
        }
    }
}
