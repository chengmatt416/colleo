import CryptoKit
import Foundation

public enum PolicyConfigError: Error, Equatable, Sendable {
    case fileMissing(String)
    case invalidManifest(String)
    case integrityKeyMissing
    case integrityMismatch
    case bossConfirmationRequired
}

/// Strictly decoded Runtime Configuration manifest (`config/runtime_config.json`).
public struct RuntimeConfigManifest: Codable, Equatable, Sendable {
    public struct Concurrency: Codable, Equatable, Sendable {
        public var max_concurrent_surfaces: Int
        public var boss_preemption_mode: String
        public var lease_wait_timeout_ms: Int
        public var paused_lease_ttl_ms: Int
        public var default_lease_ttl_ms: Int
    }
    public struct SettleAndTiming: Codable, Equatable, Sendable {
        public var settle_quiet_window_ms: Int
        public var settle_max_wait_ms: Int
        public var settle_poll_interval_ms: Int
        public var action_timeout_ms: Int
        public var frame_diff_threshold: Double
        public var optimistic_feedback_target_ms: Int
    }
    public struct PlanLimits: Codable, Equatable, Sendable {
        public var plan_tick_interval_ms: Int
        public var max_strokes_per_plan: Int
        public var max_points_per_stroke: Int
        public var max_clicks_per_burst: Int
        public var max_loop_iterations: Int
        public var max_no_progress: Int
        public var max_plan_duration_ms: Int
        public var max_bounds_drift_px: Double
        public var max_inter_click_delay_ms: Int
    }
    public struct Lockdown: Codable, Equatable, Sendable {
        public var max_lockdown_duration_ms: Int
        public var policy_countdown_ms: Int
        public var emergency_abort_chord: String
        public var abort_chord_window_ms: Int
        public var restore_cursor_on_exit: Bool
        public var system_security_agents: [String]
    }
    public struct PiPSize: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int
    }
    public struct PiPUI: Codable, Equatable, Sendable {
        public var overlay_refresh_hz: Int
        public var show_ghost_cursor: Bool
        public var show_diff_highlights: Bool
        public var diff_highlight_duration_ms: Int
        public var default_pip_size: PiPSize
        public var multi_surface_layout: String
        public var auto_collapse_when_idle: Bool
    }
    public struct MCPTransport: Codable, Equatable, Sendable {
        public var kind: String
        public var host: String
        public var port: Int
        public var auth_scope: String
    }
    public struct MCPRateLimits: Codable, Equatable, Sendable {
        public var staff_requests_per_min: Int
        public var low_level_requests_per_min: Int
    }
    public struct MCP: Codable, Equatable, Sendable {
        public var staff_server_transport: MCPTransport
        public var low_level_server_transport: MCPTransport
        public var allowed_clients: [String]
        public var rate_limits: MCPRateLimits
    }
    public struct AppClassifications: Codable, Equatable, Sendable {
        public var browser_bundle_ids: [String]
        public var default_excluded_app_categories: [String]
        public var excluded_bundle_ids: [String]
        public var exclusive_per_app_bundle_ids: [String]
        public var known_canvas_apps: [String]
    }
    public struct FastPathPattern: Codable, Equatable, Sendable {
        public var name: String
        public var pattern: String
        public var action: String
    }
    public struct FastPathGrammar: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var patterns: [FastPathPattern]
    }

    public var schema_version: String
    public var concurrency: Concurrency
    public var settle_and_timing: SettleAndTiming
    public var plan_limits: PlanLimits
    public var lockdown: Lockdown
    public var pip_ui: PiPUI
    public var mcp: MCP
    public var app_classifications: AppClassifications
    public var fast_path_grammar: FastPathGrammar

    public static func load(from url: URL) throws -> RuntimeConfigManifest {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PolicyConfigError.fileMissing(url.path)
        }
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(RuntimeConfigManifest.self, from: data)
        guard decoded.schema_version == "1.0.0", decoded.concurrency.max_concurrent_surfaces >= 1 else {
            throw PolicyConfigError.invalidManifest("Invalid schema_version or max_concurrent_surfaces < 1")
        }
        return decoded
    }
}

/// Strictly decoded Integrity-Protected Security Policy manifest (`config/security_policy.json`).
public struct SecurityPolicyManifest: Codable, Equatable, Sendable {
    public struct TrustedApp: Codable, Equatable, Sendable {
        public var bundle_id: String
        public var team_id: String
        public var designated_requirement: String
        public var cdhash: String?
        public var allow_bg_automation: Bool
        public var allow_vault_entry: Bool
        public var exclusive_per_app: Bool?

        public init(bundle_id: String, team_id: String, designated_requirement: String, cdhash: String? = nil,
                    allow_bg_automation: Bool = true, allow_vault_entry: Bool = true, exclusive_per_app: Bool? = nil)
        {
            self.bundle_id = bundle_id
            self.team_id = team_id
            self.designated_requirement = designated_requirement
            self.cdhash = cdhash
            self.allow_bg_automation = allow_bg_automation
            self.allow_vault_entry = allow_vault_entry
            self.exclusive_per_app = exclusive_per_app
        }
    }
    public struct LockdownRule: Codable, Equatable, Sendable {
        public var target_app: String
        public var action_class: String
        public var max_duration_ms: Int
    }
    public struct Tier2Rule: Codable, Equatable, Sendable {
        public var secret_handle: String
        public var trusted_app: String
        public var origin: String
        public var field_locator: String

        public init(secret_handle: String, trusted_app: String, origin: String, field_locator: String) {
            self.secret_handle = secret_handle
            self.trusted_app = trusted_app
            self.origin = origin
            self.field_locator = field_locator
        }
    }
    public struct SafetyGateRules: Codable, Equatable, Sendable {
        public var risk_threshold: Double
        public var hard_deny_patterns: [String]
        public var always_confirm_classes: [String]
        public var disallowed_plan_verbs: [String]
        public var tier2_field_keywords: [String]

        public init(risk_threshold: Double, hard_deny_patterns: [String], always_confirm_classes: [String],
                    disallowed_plan_verbs: [String], tier2_field_keywords: [String])
        {
            self.risk_threshold = risk_threshold
            self.hard_deny_patterns = hard_deny_patterns
            self.always_confirm_classes = always_confirm_classes
            self.disallowed_plan_verbs = disallowed_plan_verbs
            self.tier2_field_keywords = tier2_field_keywords
        }
    }

    public var policy_version: String
    public var trusted_apps: [TrustedApp]
    public var lockdown_policies: [LockdownRule]
    public var vault_tier2_allowlist: [Tier2Rule]
    public var safety_gate_rules: SafetyGateRules
    public var default_excluded_categories: [String]
    public var blocked_origins: [String]

    public init(policy_version: String, trusted_apps: [TrustedApp], lockdown_policies: [LockdownRule],
                vault_tier2_allowlist: [Tier2Rule], safety_gate_rules: SafetyGateRules,
                default_excluded_categories: [String], blocked_origins: [String])
    {
        self.policy_version = policy_version
        self.trusted_apps = trusted_apps
        self.lockdown_policies = lockdown_policies
        self.vault_tier2_allowlist = vault_tier2_allowlist
        self.safety_gate_rules = safety_gate_rules
        self.default_excluded_categories = default_excluded_categories
        self.blocked_origins = blocked_origins
    }

    public func canonicalData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }
}

/// HMAC-SHA256 tamper verifier using CryptoKit. Any external edit fails closed.
public final class PolicyIntegrityStore: @unchecked Sendable {
    private let policyURL: URL
    private let macURL: URL
    private let loadKey: () -> Data?
    private let saveKey: (Data) throws -> Void

    public init(policyURL: URL, macURL: URL, loadKey: @escaping () -> Data?, saveKey: @escaping (Data) throws -> Void) {
        self.policyURL = policyURL
        self.macURL = macURL
        self.loadKey = loadKey
        self.saveKey = saveKey
    }

    public func signAndSave(_ policy: SecurityPolicyManifest, bossConfirmed: Bool) throws {
        guard bossConfirmed else { throw PolicyConfigError.bossConfirmationRequired }
        let keyData: Data
        if let existing = loadKey() {
            keyData = existing
        } else {
            let fresh = SymmetricKey(size: .bits256)
            keyData = fresh.withUnsafeBytes { Data($0) }
            try saveKey(keyData)
        }
        let canonical = try policy.canonicalData()
        let mac = HMAC<SHA256>.authenticationCode(for: canonical, using: SymmetricKey(data: keyData))
        let hex = mac.map { String(format: "%02x", $0) }.joined()
        let dir = policyURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(policy).write(to: policyURL, options: .atomic)
        try Data((hex + "\n").utf8).write(to: macURL, options: .atomic)
    }

    public func loadAndVerify() throws -> SecurityPolicyManifest {
        guard FileManager.default.fileExists(atPath: policyURL.path) else {
            throw PolicyConfigError.fileMissing(policyURL.path)
        }
        guard FileManager.default.fileExists(atPath: macURL.path) else {
            throw PolicyConfigError.integrityMismatch
        }
        guard let keyData = loadKey() else {
            throw PolicyConfigError.integrityKeyMissing
        }
        let raw = try Data(contentsOf: policyURL)
        let policy = try JSONDecoder().decode(SecurityPolicyManifest.self, from: raw)
        let canonical = try policy.canonicalData()
        let expected = HMAC<SHA256>.authenticationCode(for: canonical, using: SymmetricKey(data: keyData))
            .map { String(format: "%02x", $0) }.joined()
        let actual = try String(contentsOf: macURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard expected == actual else {
            throw PolicyConfigError.integrityMismatch
        }
        return policy
    }
}
