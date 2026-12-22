import CryptoKit
import Foundation
import Testing
@testable import ColleoClient
import ColleoCore

/// Verification Matrix (Section 10): T8, T9, T10, T12 in native Swift.
@Suite struct VaultAndPolicyTests {
    private func makePolicyStore(dir: URL, trustedApps: [SecurityPolicyManifest.TrustedApp] = [],
                                 tier2Allowlist: [SecurityPolicyManifest.Tier2Rule] = []) throws -> PolicyIntegrityStore
    {
        var savedKey: Data?
        let store = PolicyIntegrityStore(
            policyURL: dir.appendingPathComponent("security_policy.json"),
            macURL: dir.appendingPathComponent("security_policy.mac"),
            loadKey: { savedKey },
            saveKey: { savedKey = $0 }
        )
        let manifest = SecurityPolicyManifest(
            policy_version: "1.0.0",
            trusted_apps: trustedApps,
            lockdown_policies: [],
            vault_tier2_allowlist: tier2Allowlist,
            safety_gate_rules: .init(
                risk_threshold: 0.6,
                hard_deny_patterns: ["rm -rf"],
                always_confirm_classes: ["vault_tier2_entry"],
                disallowed_plan_verbs: ["navigate", "fill_secret"],
                tier2_field_keywords: ["credit card", "cvv"]
            ),
            default_excluded_categories: ["unsigned", "adhoc_signed", "terminal", "shell", "password_manager"],
            blocked_origins: ["file://", "data:", "javascript:"]
        )
        try store.signAndSave(manifest, bossConfirmed: true)
        return store
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ff-vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // T8: Tier 1 auto-fill, zero clipboard, fail-closed mask check, zero plaintext in logs/handles
    @Test func t8_tier1AutoFillAndMaskFailClosed() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let trusted = SecurityPolicyManifest.TrustedApp(
            bundle_id: "com.apple.Safari",
            team_id: "APPLE123",
            designated_requirement: "identifier com.apple.Safari"
        )
        let store = try makePolicyStore(dir: dir, trustedApps: [trusted])
        var logs: [String] = []
        var injectedPayload: Data?
        let vault = ConfidentialVault(
            policyStore: store,
            browserBundleIDs: ["com.apple.Safari"],
            verifySignature: { _ in
                AppSignatureInfo(bundleID: "com.apple.Safari", teamID: "APPLE123",
                                 designatedRequirement: "identifier com.apple.Safari", isValid: true, isAdHoc: false)
            },
            injectBytes: { data, _ in injectedPayload = data; return true }
        )
        vault.onLog = { logs.append($0) }

        let secret = "s3cr3t-passw0rd-value"
        let meta = VaultHandleMetadata(secret_handle: "sec_gh", label: "GitHub Password",
                                       field_tier: .osVerifiedOnly,
                                       bound_apps: ["com.apple.Safari"],
                                       bound_origins: ["https://github.com"])
        try vault.storeSecret(metadata: meta, plaintext: secret)

        // Handles never leak plaintext
        let handles = try vault.listHandles(forApp: "com.apple.Safari", origin: "https://github.com")
        #expect(handles.count == 1 && handles[0].secret_handle == "sec_gh")

        // Fail-closed when SecureFieldMask is inactive
        let unmasked = VaultFillTarget(
            bundleID: "com.apple.Safari",
            processIdentity: ProcessIdentity(pid: 42, startSec: 100, startUsec: 0),
            fieldLocator: "pw",
            isOSVerifiedSecureField: true,
            boundingBox: CGRect(x: 10, y: 10, width: 120, height: 28),
            browserOrigin: "https://github.com",
            secureFieldMaskActive: false
        )
        #expect(throws: VaultError.maskVerificationFailed) {
            _ = try vault.fillSecret(handle: "sec_gh", target: unmasked)
        }

        // Auto-fill succeeds when mask active, zero clipboard, plaintext absent from logs
        let valid = VaultFillTarget(
            bundleID: "com.apple.Safari",
            processIdentity: ProcessIdentity(pid: 42, startSec: 100, startUsec: 0),
            fieldLocator: "pw",
            isOSVerifiedSecureField: true,
            boundingBox: CGRect(x: 10, y: 10, width: 120, height: 28),
            browserOrigin: "https://github.com",
            secureFieldMaskActive: true
        )
        let receipt = try vault.fillSecret(handle: "sec_gh", target: valid)
        #expect(!receipt.usedClipboard)
        #expect(injectedPayload == Data(secret.utf8))
        #expect(logs.allSatisfy { !$0.contains(secret) })

        // Blocked origin refused
        var badOrigin = valid
        badOrigin.browserOrigin = "file:///tmp/evil.html"
        #expect(throws: VaultError.blockedOrigin("file:///tmp/evil.html")) {
            _ = try vault.fillSecret(handle: "sec_gh", target: badOrigin)
        }
    }

    // T9: Tier 2 requires consent and persists bounding-box redaction mask
    @Test func t9_tier2ConsentAndPersistentMask() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let trusted = SecurityPolicyManifest.TrustedApp(
            bundle_id: "com.apple.Safari",
            team_id: "APPLE123",
            designated_requirement: "identifier com.apple.Safari"
        )
        let store = try makePolicyStore(dir: dir, trustedApps: [trusted])
        var sawDialogLock = false
        let vault = ConfidentialVault(
            policyStore: store,
            browserBundleIDs: ["com.apple.Safari"],
            verifySignature: { _ in
                AppSignatureInfo(bundleID: "com.apple.Safari", teamID: "APPLE123",
                                 designatedRequirement: "identifier com.apple.Safari", isValid: true, isAdHoc: false)
            },
            injectBytes: { _, _ in true }
        )
        vault.requestTier2Consent = { _, _ in
            sawDialogLock = vault.blocksAllSyntheticInput  // synthetic input hard-blocked during consent!
            return true
        }
        let meta = VaultHandleMetadata(secret_handle: "sec_cc", label: "Work Card",
                                       field_tier: .nonOSVerified,
                                       bound_apps: ["com.apple.Safari"],
                                       bound_origins: ["https://checkout.example"])
        try vault.storeSecret(metadata: meta, plaintext: "4111-1111-1111-1111")
        let box = CGRect(x: 50, y: 80, width: 200, height: 32)
        let target = VaultFillTarget(
            bundleID: "com.apple.Safari",
            processIdentity: ProcessIdentity(pid: 99, startSec: 200, startUsec: 0),
            fieldLocator: "cc_number",
            isOSVerifiedSecureField: false,
            boundingBox: box,
            browserOrigin: "https://checkout.example"
        )
        let receipt = try vault.fillSecret(handle: "sec_cc", target: target)
        #expect(sawDialogLock)
        #expect(!vault.blocksAllSyntheticInput)
        #expect(receipt.redactionMaskPersisted)
        #expect(vault.persistentRedactionMasks["com.apple.Safari"] == [box])
    }

    // T10: Spoofed app with identical bundle ID rejected by SecCode check + bulk trust exclusions
    @Test func t10_spoofedAppRejectedAndBulkTrustExclusions() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let trusted = SecurityPolicyManifest.TrustedApp(
            bundle_id: "com.apple.Safari",
            team_id: "APPLE123",
            designated_requirement: "identifier com.apple.Safari"
        )
        let store = try makePolicyStore(dir: dir, trustedApps: [trusted])
        let vault = ConfidentialVault(
            policyStore: store,
            browserBundleIDs: ["com.apple.Safari"],
            verifySignature: { _ in
                // Spoofed/ad-hoc binary pretending to be Safari
                AppSignatureInfo(bundleID: "com.apple.Safari", teamID: "EVIL999",
                                 designatedRequirement: "adhoc", isValid: true, isAdHoc: true)
            },
            injectBytes: { _, _ in true }
        )
        try vault.storeSecret(
            metadata: VaultHandleMetadata(secret_handle: "sec_1", label: "Key",
                                          field_tier: .osVerifiedOnly,
                                          bound_apps: ["com.apple.Safari"],
                                          bound_origins: ["https://example.com"]),
            plaintext: "topsecret"
        )
        let target = VaultFillTarget(
            bundleID: "com.apple.Safari",
            processIdentity: ProcessIdentity(pid: 777, startSec: 300, startUsec: 0),
            fieldLocator: "pw",
            isOSVerifiedSecureField: true,
            boundingBox: CGRect(x: 0, y: 0, width: 10, height: 10),
            browserOrigin: "https://example.com"
        )
        #expect(throws: VaultError.signatureInvalid("Code signing verification failed for com.apple.Safari")) {
            _ = try vault.fillSecret(handle: "sec_1", target: target)
        }

        // Bulk trust excludes unsigned, ad-hoc, terminals, shells, password managers
        let policy = try store.loadAndVerify()
        let eligible = ConfidentialVault.eligibleBulkTrustApps(from: [
            AppSignatureInfo(bundleID: "com.apple.Mail", teamID: "APPLE", designatedRequirement: "ok", isValid: true, isAdHoc: false, category: "mail"),
            AppSignatureInfo(bundleID: "com.apple.Terminal", teamID: "APPLE", designatedRequirement: "ok", isValid: true, isAdHoc: false, category: "terminal"),
            AppSignatureInfo(bundleID: "com.local.Adhoc", teamID: nil, designatedRequirement: "adhoc", isValid: true, isAdHoc: true, category: "app"),
        ], policy: policy)
        #expect(eligible.map(\.bundle_id) == ["com.apple.Mail"])
    }

    // T12: Swift HMAC tamper detection fails closed
    @Test func t12_tamperedPolicyFailsClosed() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try makePolicyStore(dir: dir)
        let policyURL = dir.appendingPathComponent("security_policy.json")
        var text = try String(contentsOf: policyURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "0.6", with: "0.01")
        try text.write(to: policyURL, atomically: true, encoding: .utf8)
        #expect(throws: PolicyConfigError.integrityMismatch) {
            _ = try store.loadAndVerify()
        }
    }
}
