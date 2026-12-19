import ServiceManagement

// Only requested from a user-confirmed action. The daemon may still be running
// the preceding bundle's executable and requiring its exact client cdhash.
@MainActor
enum FanServiceRepair {
    static func replace(validate: () throws -> Void, remove: () async throws -> Void,
                        install: () throws -> Void) async throws {
        try validate()
        try await remove()
        try validate()
        try install()
    }
}

extension FanControlClient {
    public func repairService() async {
        guard beginRepair() else { return }
        let service = SMAppService.daemon(plistName: FanControlConfiguration.daemonPlist)
        do {
            try await FanServiceRepair.replace(validate: { try validateService() }, remove: {
                try await service.unregister()
            }, install: { try service.register() })
            finishRepair(error: nil)
        } catch {
            finishRepair(error: error)
        }
    }
}
