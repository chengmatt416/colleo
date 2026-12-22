import CryptoKit
import Foundation
import ColleoCore
import Security

public enum VaultError: Error, Equatable, Sendable {
    case handleNotFound(String)
    case appNotTrusted(String)
    case signatureInvalid(String)
    case appOrOriginMismatch(String)
    case blockedOrigin(String)
    case originUnavailable
    case maskVerificationFailed
    case consentDenied
    case vaultTargetLost
    case syntheticInputBlocked
    case policyTampered
}

public enum VaultFieldTier: String, Codable, Sendable {
    case osVerifiedOnly = "OS_VERIFIED_ONLY"
    case nonOSVerified = "NON_OS_VERIFIED"
}

/// Opaque metadata exposed to brain / Staff / MCP callers. NEVER contains plaintext.
public struct VaultHandleMetadata: Codable, Equatable, Sendable {
    public var secret_handle: String
    public var label: String
    public var field_tier: VaultFieldTier
    public var bound_apps: [String]
    public var bound_origins: [String]

    public init(secret_handle: String, label: String, field_tier: VaultFieldTier,
                bound_apps: [String], bound_origins: [String])
    {
        self.secret_handle = secret_handle
        self.label = label
        self.field_tier = field_tier
        self.bound_apps = bound_apps
        self.bound_origins = bound_origins
    }
}

public struct AppSignatureInfo: Equatable, Sendable {
    public var bundleID: String
    public var teamID: String?
    public var designatedRequirement: String?
    public var cdhash: String?
    public var isValid: Bool
    public var isAdHoc: Bool
    public var category: String

    public init(bundleID: String, teamID: String?, designatedRequirement: String?, cdhash: String? = nil,
                isValid: Bool, isAdHoc: Bool, category: String = "app")
    {
        self.bundleID = bundleID
        self.teamID = teamID
        self.designatedRequirement = designatedRequirement
        self.cdhash = cdhash
        self.isValid = isValid
        self.isAdHoc = isAdHoc
        self.category = category
    }
}

public struct VaultFillTarget: Equatable, Sendable {
    public var bundleID: String
    public var processIdentity: ProcessIdentity
    public var fieldLocator: String
    public var isOSVerifiedSecureField: Bool
    public var boundingBox: CGRect
    public var browserOrigin: String?
    public var secureFieldMaskActive: Bool

    public init(bundleID: String, processIdentity: ProcessIdentity, fieldLocator: String,
                isOSVerifiedSecureField: Bool, boundingBox: CGRect, browserOrigin: String? = nil,
                secureFieldMaskActive: Bool = true)
    {
        self.bundleID = bundleID
        self.processIdentity = processIdentity
        self.fieldLocator = fieldLocator
        self.isOSVerifiedSecureField = isOSVerifiedSecureField
        self.boundingBox = boundingBox
        self.browserOrigin = browserOrigin
        self.secureFieldMaskActive = secureFieldMaskActive
    }
}

public struct VaultFillReceipt: Equatable, Sendable {
    public var secretHandle: String
    public var fieldTier: VaultFieldTier
    public var usedClipboard: Bool
    public var injectedByteCount: Int
    public var redactionMaskPersisted: Bool
}

/// Live macOS Code Signing verifier via `SecCode` / `SecStaticCode`.
public enum CodeSigningVerifier {
    public static func inspect(pid: pid_t, fallbackBundleID: String) -> AppSignatureInfo {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else {
            return AppSignatureInfo(bundleID: fallbackBundleID, teamID: nil, designatedRequirement: nil,
                                    isValid: false, isAdHoc: false)
        }
        let valid = SecCodeCheckValidity(code, [], nil) == errSecSuccess
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return AppSignatureInfo(bundleID: fallbackBundleID, teamID: nil, designatedRequirement: nil,
                                    isValid: false, isAdHoc: false)
        }
        var infoCF: CFDictionary?
        var teamID: String?
        var cdhash: String?
        var adHoc = false
        var bundleID = fallbackBundleID
        if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
           let dict = infoCF as? [String: Any]
        {
            teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
            if let ident = dict[kSecCodeInfoIdentifier as String] as? String { bundleID = ident }
            if let hash = dict[kSecCodeInfoUnique as String] as? Data {
                cdhash = hash.map { String(format: "%02x", $0) }.joined()
            }
            let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            adHoc = (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0
        }
        var req: SecRequirement?
        var reqString: String?
        if SecCodeCopyDesignatedRequirement(staticCode, [], &req) == errSecSuccess, let req {
            var str: CFString?
            if SecRequirementCopyString(req, [], &str) == errSecSuccess { reqString = str as String? }
        }
        return AppSignatureInfo(bundleID: bundleID, teamID: teamID, designatedRequirement: reqString,
                                cdhash: cdhash, isValid: valid, isAdHoc: adHoc)
    }
}

/// In-process isolated Zero-Knowledge Confidential Vault (Section 7).
/// Cleanly behind a narrow interface for future extraction into a dedicated XPC helper.
public final class ConfidentialVault: @unchecked Sendable {
    private struct SealedSecret {
        var metadata: VaultHandleMetadata
        var combinedCiphertext: Data  // AES-256-GCM nonce + ciphertext + tag
    }

    private let masterKey: SymmetricKey
    private let policyStore: PolicyIntegrityStore
    private let browserBundleIDs: Set<String>
    private var entries: [String: SealedSecret] = [:]

    /// Active persistent Tier 2 bounding-box redaction masks (bundleID -> [CGRect]).
    public private(set) var persistentRedactionMasks: [String: [CGRect]] = [:]

    /// Global anti-self-approval latch: true while ANY Vault consent, trust-registry,
    /// or policy-edit dialog is open. Blocks all synthetic/agent input globally.
    public private(set) var blocksAllSyntheticInput: Bool = false

    /// Testable platform hooks.
    public var verifySignature: (VaultFillTarget) -> AppSignatureInfo
    public var injectBytes: (Data, VaultFillTarget) -> Bool
    public var currentTargetCheck: () -> VaultFillTarget?
    public var requestTier2Consent: (VaultHandleMetadata, VaultFillTarget) -> Bool
    public var onLog: (String) -> Void = { _ in }

    public init(
        masterKey: SymmetricKey = SymmetricKey(size: .bits256),
        policyStore: PolicyIntegrityStore,
        browserBundleIDs: Set<String>,
        verifySignature: @escaping (VaultFillTarget) -> AppSignatureInfo = {
            CodeSigningVerifier.inspect(pid: $0.processIdentity.pid, fallbackBundleID: $0.bundleID)
        },
        injectBytes: @escaping (Data, VaultFillTarget) -> Bool = { _, _ in false },
        currentTargetCheck: @escaping () -> VaultFillTarget? = { nil },
        requestTier2Consent: @escaping (VaultHandleMetadata, VaultFillTarget) -> Bool = { _, _ in false }
    ) {
        self.masterKey = masterKey
        self.policyStore = policyStore
        self.browserBundleIDs = browserBundleIDs
        self.verifySignature = verifySignature
        self.injectBytes = injectBytes
        self.currentTargetCheck = currentTargetCheck
        self.requestTier2Consent = requestTier2Consent
    }

    /// Store a secret encrypted at rest with AES-256-GCM; plaintext is immediately zeroed.
    public func storeSecret(metadata: VaultHandleMetadata, plaintext: String) throws {
        var bytes = Data(plaintext.utf8)
        defer { zero(&bytes) }
        let sealed = try AES.GCM.seal(bytes, using: masterKey)
        guard let combined = sealed.combined else { throw VaultError.handleNotFound(metadata.secret_handle) }
        entries[metadata.secret_handle] = SealedSecret(metadata: metadata, combinedCiphertext: combined)
    }

    /// Returns ONLY opaque metadata handles permitted for the app/origin—never secret values.
    public func listHandles(forApp bundleID: String, origin: String?) throws -> [VaultHandleMetadata] {
        _ = try verifyPolicyOrThrow()
        return entries.values
            .map(\.metadata)
            .filter { meta in
                guard meta.bound_apps.contains(bundleID) else { return false }
                if let origin, !meta.bound_origins.isEmpty {
                    return meta.bound_origins.contains(origin)
                }
                return true
            }
            .sorted { $0.secret_handle < $1.secret_handle }
    }

    /// Onboarding one-click helper: returns eligible validly signed apps while excluding
    /// unsigned, ad-hoc, terminals, shells, script hosts, and password managers per policy.
    public static func eligibleBulkTrustApps(from installed: [AppSignatureInfo],
                                             policy: SecurityPolicyManifest) -> [SecurityPolicyManifest.TrustedApp]
    {
        let excluded = Set(policy.default_excluded_categories.map { $0.lowercased() })
        return installed.compactMap { app in
            if !app.isValid { return nil }
            if app.isAdHoc && excluded.contains("adhoc_signed") { return nil }
            if excluded.contains(app.category.lowercased()) { return nil }
            guard let team = app.teamID, !team.isEmpty,
                  let req = app.designatedRequirement, !req.isEmpty else { return nil }
            return SecurityPolicyManifest.TrustedApp(
                bundle_id: app.bundleID,
                team_id: team,
                designated_requirement: req,
                cdhash: app.cdhash,
                allow_bg_automation: true,
                allow_vault_entry: true
            )
        }
    }

    public func beginProtectedDialog() { blocksAllSyntheticInput = true }
    public func endProtectedDialog() { blocksAllSyntheticInput = false }

    public func clearRedactionMasks(forApp bundleID: String) {
        persistentRedactionMasks.removeValue(forKey: bundleID)
    }

    /// Directly injects decrypted bytes into a verified field without using the clipboard.
    public func fillSecret(handle: String, target: VaultFillTarget) throws -> VaultFillReceipt {
        let policy = try verifyPolicyOrThrow()
        guard let sealed = entries[handle] else { throw VaultError.handleNotFound(handle) }
        let meta = sealed.metadata

        // 1. Cryptographic Trusted App Registry verification (defeats spoofed bundle IDs).
        guard let trusted = policy.trusted_apps.first(where: { $0.bundle_id == target.bundleID && $0.allow_vault_entry }) else {
            throw VaultError.appNotTrusted(target.bundleID)
        }
        let sig = verifySignature(target)
        guard sig.isValid, !sig.isAdHoc,
              sig.teamID == trusted.team_id,
              sig.designatedRequirement == trusted.designated_requirement,
              (trusted.cdhash == nil || sig.cdhash == trusted.cdhash)
        else {
            throw VaultError.signatureInvalid("Code signing verification failed for \(target.bundleID)")
        }

        // 2. App & browser origin binding.
        guard meta.bound_apps.contains(target.bundleID) else {
            throw VaultError.appOrOriginMismatch(target.bundleID)
        }
        let verifiedOrigin: String
        if browserBundleIDs.contains(target.bundleID) {
            guard let origin = target.browserOrigin?.trimmingCharacters(in: .whitespacesAndNewlines), !origin.isEmpty else {
                throw VaultError.originUnavailable
            }
            let lower = origin.lowercased()
            if policy.blocked_origins.contains(where: { lower.hasPrefix($0.lowercased()) }) {
                throw VaultError.blockedOrigin(origin)
            }
            guard meta.bound_origins.contains(origin) else {
                throw VaultError.appOrOriginMismatch(origin)
            }
            verifiedOrigin = origin
        } else {
            verifiedOrigin = ""
        }

        // 3. Tier 1 vs Tier 2 authorization and capture redaction checks.
        let tier: VaultFieldTier
        var persistedMask = false
        if target.isOSVerifiedSecureField {
            tier = .osVerifiedOnly
            guard target.secureFieldMaskActive else {
                throw VaultError.maskVerificationFailed
            }
        } else {
            tier = .nonOSVerified
            // Persist redaction mask BEFORE, DURING, and AFTER entry.
            var masks = persistentRedactionMasks[target.bundleID] ?? []
            masks.append(target.boundingBox)
            persistentRedactionMasks[target.bundleID] = masks
            persistedMask = true

            let preauthorized = policy.vault_tier2_allowlist.contains {
                $0.secret_handle == handle
                    && $0.trusted_app == target.bundleID
                    && $0.origin == verifiedOrigin
                    && $0.field_locator == target.fieldLocator
            }
            if !preauthorized {
                beginProtectedDialog()
                defer { endProtectedDialog() }
                guard requestTier2Consent(meta, target) else {
                    throw VaultError.consentDenied
                }
            }
        }

        // 4. Re-verify target focus & ProcessIdentity immediately before decryption/injection.
        if let live = currentTargetCheck() {
            guard live.processIdentity == target.processIdentity && live.fieldLocator == target.fieldLocator else {
                throw VaultError.vaultTargetLost
            }
        }

        // 5. Decrypt strictly in-memory for minimal duration, inject directly, zero buffer.
        let box = try AES.GCM.SealedBox(combined: sealed.combinedCiphertext)
        var plaintext = try AES.GCM.open(box, using: masterKey)
        defer { zero(&plaintext) }
        let injectedCount = plaintext.count
        let ok = injectBytes(plaintext, target)
        guard ok else {
            throw VaultError.vaultTargetLost
        }
        // Never log plaintext—only handle ID, tier, and byte count.
        onLog("vault fill ok: handle=\(handle) tier=\(tier.rawValue) bytes=\(injectedCount) clipboard=false")
        return VaultFillReceipt(
            secretHandle: handle,
            fieldTier: tier,
            usedClipboard: false,
            injectedByteCount: injectedCount,
            redactionMaskPersisted: persistedMask
        )
    }

    private func verifyPolicyOrThrow() throws -> SecurityPolicyManifest {
        do {
            return try policyStore.loadAndVerify()
        } catch {
            throw VaultError.policyTampered
        }
    }

    private func zero(_ data: inout Data) {
        data.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress, ptr.count > 0 else { return }
            _ = memset_s(base, ptr.count, 0, ptr.count)
        }
        data = Data()
    }
}
