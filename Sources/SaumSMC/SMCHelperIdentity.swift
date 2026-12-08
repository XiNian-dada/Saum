import CryptoKit
import Darwin
import Foundation
import Security

/// The installation's protected LaunchDaemon arguments bind commands to the
/// enrolled signing publisher (or a specific build hash) and owner UID, using
/// the kernel's connection audit token.
public struct SMCHelperIdentity {
    public static let appIdentifier = "com.leeinx.saum"
    /// Exact allowlist of Hardened Runtime privacy entitlements shipped in
    /// Packaging/Saum.entitlements. Any debugging, DYLD injection, library
    /// validation bypass, or unexpected entitlement is strictly rejected.
    public static let allowedEntitlementKeys: Set<String> = [
        "com.apple.security.personal-information.calendars",
        "com.apple.security.personal-information.location",
        "com.apple.security.automation.apple-events",
        "com.apple.security.device.bluetooth",
        "com.apple.security.device.camera"
    ]
    private let allowedUID: uid_t
    private let requirement: SecRequirement
    private let pinnedPublisherDigest: String?

    public init?(allowedUID: uid_t, publisherDigest: String) {
        guard allowedUID != 0, Self.isPublisherDigest(publisherDigest) else { return nil }
        let expression = "identifier \"\(Self.appIdentifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        self.allowedUID = allowedUID
        self.requirement = requirement
        self.pinnedPublisherDigest = publisherDigest
    }

    public init?(allowedUID: uid_t, codeHash: String) {
        guard allowedUID != 0, Self.isCodeHash(codeHash) else { return nil }
        let expression = "identifier \"\(Self.appIdentifier)\" and cdhash H\"\(codeHash)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        self.allowedUID = allowedUID
        self.requirement = requirement
        self.pinnedPublisherDigest = nil
    }

    public static func isCodeHash(_ hash: String) -> Bool {
        hash.utf8.count == 40 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func isPublisherDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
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
        return Self.validateRunningCode(code, requirement: requirement, pinnedPublisherDigest: pinnedPublisherDigest)
    }

    public static func currentAppCodeHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              validateRunningCode(code, requirement: nil, pinnedPublisherDigest: nil),
              let info = signingInformation(code, flags: SecCSFlags(rawValue: kSecCSSigningInformation)),
              info[kSecCodeInfoIdentifier] as? String == appIdentifier,
              leafCertificateDigest(from: info) != nil,
              let hash = info[kSecCodeInfoUnique] as? Data else { return nil }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        return isCodeHash(hex) ? hex : nil
    }

    public static func currentAppPublisherDigest() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              validateRunningCode(code, requirement: nil, pinnedPublisherDigest: nil),
              let info = signingInformation(code, flags: SecCSFlags(rawValue: kSecCSSigningInformation)),
              info[kSecCodeInfoIdentifier] as? String == appIdentifier,
              let digest = leafCertificateDigest(from: info),
              isPublisherDigest(digest) else { return nil }
        return digest
    }

    public static func hasAllowedEntitlements(_ entitlements: [String: Any]) -> Bool {
        for (key, value) in entitlements {
            guard allowedEntitlementKeys.contains(key),
                  CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(),
                  (value as? Bool) == true
            else { return false }
        }
        return true
    }

    private static func leafCertificateDigest(from info: [CFString: Any]) -> String? {
        guard let certificates = info[kSecCodeInfoCertificates] as? [SecCertificate],
              let leaf = certificates.first else {
            return nil
        }
        let der = SecCertificateCopyData(leaf) as Data
        guard !der.isEmpty else { return nil }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    private static func validateRunningCode(
        _ code: SecCode,
        requirement: SecRequirement?,
        pinnedPublisherDigest: String?
    ) -> Bool {
        guard SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              let info = signingInformation(code, flags: SecCSFlags(rawValue: kSecCSDynamicInformation | kSecCSSigningInformation)),
              let status = info[kSecCodeInfoStatus] as? UInt32,
              let flags = info[kSecCodeInfoFlags] as? UInt32,
              status & SecCodeStatus.debugged.rawValue == 0,
              flags & SecCodeSignatureFlags.runtime.rawValue != 0 else { return false }
        if let expectedPublisher = pinnedPublisherDigest {
            guard info[kSecCodeInfoIdentifier] as? String == appIdentifier,
                  leafCertificateDigest(from: info) == expectedPublisher else {
                return false
            }
        }
        // Only the exact Hardened Runtime privacy entitlements shipped in
        // Packaging/Saum.entitlements are allowed for hardware control.
        if let entitlements = info[kSecCodeInfoEntitlementsDict] {
            guard let dict = entitlements as? [String: Any] else { return false }
            return hasAllowedEntitlements(dict)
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
