import Foundation
import Security

public struct FanSignedIdentity: Sendable {
    public let identifier: String
    public let teamIdentifier: String
    public let cdhash: String
    public var requirement: String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\" and cdhash H\"\(cdhash)\""
    }
}

public enum FanSigningPolicy {
    /// Rejects unsigned/ad-hoc packages. The helper and client both validate the opposite endpoint.
    public static func identity(at url: URL, expectedIdentifier: String) throws -> FanSignedIdentity {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw failure("无法读取嵌入组件的签名。")
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
              let hash = values[kSecCodeInfoUnique as String] as? Data,
              identifier == expectedIdentifier, !hash.isEmpty,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else {
            throw failure("风扇控制需要带开发者团队签名的 App 与 helper；本地临时签名版本不会申请授权。")
        }
        let result = FanSignedIdentity(identifier: identifier, teamIdentifier: team,
                                       cdhash: hash.map { String(format: "%02x", $0) }.joined())
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(result.requirement as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
            throw failure("组件签名无效，或不满足受信任开发者签名要求。")
        }
        return result
    }

    private static func failure(_ message: String) -> FanControlFailure {
        FanControlFailure(code: "signature_required", message: message)
    }
}
