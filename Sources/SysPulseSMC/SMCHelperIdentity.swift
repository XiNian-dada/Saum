import Darwin
import Foundation
import Security

/// The installation's protected LaunchDaemon arguments bind commands to one
/// installed build and its owner, using the kernel's connection audit token.
public struct SMCHelperIdentity {
    public static let appIdentifier = "com.bernard.SysPulse"
    private let allowedUID: uid_t
    private let requirement: SecRequirement

    public init?(allowedUID: uid_t, codeHash: String) {
        guard allowedUID != 0, Self.isCodeHash(codeHash) else { return nil }
        let expression = "identifier \"\(Self.appIdentifier)\" and cdhash H\"\(codeHash)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        self.allowedUID = allowedUID
        self.requirement = requirement
    }

    public static func isCodeHash(_ hash: String) -> Bool {
        hash.utf8.count == 40 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public func allowsConnection(_ socket: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(socket, &uid, &gid) == 0 else { return false }
        return allows(uid: uid) {
            var token = audit_token_t()
            var length = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
                  length == MemoryLayout<audit_token_t>.size else { return nil }
            return withUnsafeBytes(of: token) { Data($0) }
        }
    }

    // The audit token has a kernel-provided PID version. Looking up a bare PID
    // or checking the executable's path could authorize a different process.
    func allows(uid: uid_t, auditToken: () -> Data?) -> Bool {
        guard uid == allowedUID, let token = auditToken(),
              token.count == MemoryLayout<audit_token_t>.size else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code else { return false }
        return Self.validateRunningCode(code, requirement: requirement)
    }

    public static func currentAppCodeHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              validateRunningCode(code, requirement: nil),
              let info = signingInformation(code, flags: SecCSFlags(rawValue: kSecCSSigningInformation)),
              info[kSecCodeInfoIdentifier] as? String == appIdentifier,
              let certificates = info[kSecCodeInfoCertificates] as? [SecCertificate], !certificates.isEmpty,
              let hash = info[kSecCodeInfoUnique] as? Data else { return nil }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        return isCodeHash(hex) ? hex : nil
    }

    private static func validateRunningCode(_ code: SecCode, requirement: SecRequirement?) -> Bool {
        guard SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              let info = signingInformation(code, flags: SecCSFlags(rawValue: kSecCSDynamicInformation | kSecCSSigningInformation)),
              let status = info[kSecCodeInfoStatus] as? UInt32,
              let flags = info[kSecCodeInfoFlags] as? UInt32,
              status & SecCodeStatus.debugged.rawValue == 0,
              flags & SecCodeSignatureFlags.runtime.rawValue != 0 else { return false }
        // The shipped app needs no entitlements. Require the same for builds
        // with hardware access, even when their certificate is enrolled.
        if let entitlements = info[kSecCodeInfoEntitlementsDict] {
            return (entitlements as? [String: Any])?.isEmpty == true
        }
        return info[kSecCodeInfoEntitlements] == nil
    }

    private static func signingInformation(_ code: SecCode, flags: SecCSFlags) -> [CFString: Any]? {
        var info: CFDictionary?
        // The C API explicitly accepts a dynamic SecCode reference for signing
        // information, including the live code status used above.
        let apiCode = unsafeBitCast(code, to: SecStaticCode.self)
        guard SecCodeCopySigningInformation(apiCode, flags, &info) == errSecSuccess else { return nil }
        return info as? [CFString: Any]
    }
}
