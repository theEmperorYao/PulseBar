import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor final class SoftwareUpdates: ObservableObject {
    static let shared = SoftwareUpdates()
    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    #endif
    @Published private(set) var automatic = false
    @Published private(set) var ready = false
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版" }

    func start() {
        #if canImport(Sparkle)
        guard controller == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = updater
        automatic = updater.updater.automaticallyChecksForUpdates
        ready = true
        #endif
    }

    func check() {
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }

    func setAutomatic(_ enabled: Bool) {
        #if canImport(Sparkle)
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automatic = updater.automaticallyChecksForUpdates
        #endif
    }
}

struct UpdateSettings: View {
    @ObservedObject private var updates = SoftwareUpdates.shared
    var body: some View {
        Section {
            HStack {
                Text("PulseBar " + updates.version)
                Spacer()
                Button("检查更新…") { updates.check() }
            }
            Toggle("每天自动检查更新", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
        } header: {
            Text("软件更新")
        } footer: {
            Text(updates.ready ? "通过 GitHub Releases 检查新版本，安装前会征求你的确认。" : "请使用打包后的应用检查更新。")
        }.disabled(!updates.ready)
    }
}
