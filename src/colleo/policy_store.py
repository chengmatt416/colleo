"""Zero-Hardcode Runtime Config & Integrity-Protected Security Policy stores.

Every operational parameter loads strictly from schema-validated JSON manifests.
Invalid configs fail fast with explicit diagnostics—zero hidden code fallbacks.
Security policies carry an HMAC-SHA256 signature envelope keyed from the macOS
Keychain (or an injected keyring provider in tests). Any external tampering
fails closed with `PolicyTamperError` until the Boss explicitly re-verifies.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import secrets
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol


class ConfigValidationError(ValueError):
    """Raised when runtime_config.json or security_policy.json fails schema validation."""


class PolicyTamperError(PermissionError):
    """Raised when security_policy.json fails HMAC-SHA256 integrity verification."""


class PolicyKeyring(Protocol):
    def get_key(self) -> bytes | None: ...
    def set_key(self, key: bytes) -> None: ...


class FileKeyring:
    """Fallback local keyring used only when Keychain is unavailable (e.g. CI/tests)."""

    def __init__(self, path: Path) -> None:
        self.path = path

    def get_key(self) -> bytes | None:
        if not self.path.is_file():
            return None
        return bytes.fromhex(self.path.read_text(encoding="utf-8").strip())

    def set_key(self, key: bytes) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, key.hex().encode("ascii"))
        finally:
            os.close(fd)


class MacKeychainKeyring:
    """Keychain-backed HMAC key provider on macOS (service/account read from caller)."""

    def __init__(self, service: str, account: str) -> None:
        self.service = service
        self.account = account

    def get_key(self) -> bytes | None:
        import subprocess

        proc = subprocess.run(
            ["security", "find-generic-password", "-s", self.service, "-a", self.account, "-w"],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            return None
        raw = proc.stdout.strip()
        return bytes.fromhex(raw) if raw else None

    def set_key(self, key: bytes) -> None:
        import subprocess

        proc = subprocess.run(
            [
                "security",
                "add-generic-password",
                "-U",
                "-s",
                self.service,
                "-a",
                self.account,
                "-w",
                key.hex(),
            ],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"Keychain write failed: {proc.stderr.strip()}")


def _canonical_json(data: Any) -> bytes:
    return json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def _validate_against_schema(value: Any, schema: dict[str, Any], path: str = "$") -> None:
    """Strict dependency-free JSON Schema validator covering the manifest rules."""
    if "const" in schema and value != schema["const"]:
        raise ConfigValidationError(f"{path}: expected constant {schema['const']!r}, got {value!r}")

    expected_type = schema.get("type")
    if isinstance(expected_type, list):
        if not any(_matches_type(value, t) for t in expected_type):
            raise ConfigValidationError(f"{path}: expected one of {expected_type}, got {type(value).__name__}")
    elif isinstance(expected_type, str):
        if not _matches_type(value, expected_type):
            raise ConfigValidationError(f"{path}: expected {expected_type}, got {type(value).__name__}")

    if "enum" in schema and value not in schema["enum"]:
        raise ConfigValidationError(f"{path}: {value!r} not in allowed enum {schema['enum']!r}")

    if isinstance(value, str):
        if "minLength" in schema and len(value) < schema["minLength"]:
            raise ConfigValidationError(f"{path}: string shorter than minLength {schema['minLength']}")

    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in schema and value < schema["minimum"]:
            raise ConfigValidationError(f"{path}: {value} < minimum {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            raise ConfigValidationError(f"{path}: {value} > maximum {schema['maximum']}")

    if isinstance(value, list) and "items" in schema:
        item_schema = schema["items"]
        for i, item in enumerate(value):
            _validate_against_schema(item, item_schema, f"{path}[{i}]")

    if isinstance(value, dict):
        required = schema.get("required", [])
        for key in required:
            if key not in value:
                raise ConfigValidationError(f"{path}: missing required key {key!r}")
        props = schema.get("properties", {})
        if schema.get("additionalProperties") is False:
            unknown = sorted(set(value.keys()) - set(props.keys()))
            if unknown:
                raise ConfigValidationError(f"{path}: unknown keys not allowed: {unknown}")
        for key, prop_val in value.items():
            if key in props:
                _validate_against_schema(prop_val, props[key], f"{path}.{key}")


def _matches_type(value: Any, kind: str) -> bool:
    if kind == "object":
        return isinstance(value, dict)
    if kind == "array":
        return isinstance(value, list)
    if kind == "string":
        return isinstance(value, str)
    if kind == "boolean":
        return isinstance(value, bool)
    if kind == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if kind == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if kind == "null":
        return value is None
    return False


@dataclass(frozen=True)
class RuntimeConfig:
    """Immutable view over a schema-validated runtime_config.json manifest."""

    raw: dict[str, Any]
    source_path: Path

    @property
    def concurrency(self) -> dict[str, Any]:
        return self.raw["concurrency"]

    @property
    def settle_and_timing(self) -> dict[str, Any]:
        return self.raw["settle_and_timing"]

    @property
    def plan_limits(self) -> dict[str, Any]:
        return self.raw["plan_limits"]

    @property
    def lockdown(self) -> dict[str, Any]:
        return self.raw["lockdown"]

    @property
    def pip_ui(self) -> dict[str, Any]:
        return self.raw["pip_ui"]

    @property
    def mcp(self) -> dict[str, Any]:
        return self.raw["mcp"]

    @property
    def app_classifications(self) -> dict[str, Any]:
        return self.raw["app_classifications"]

    @property
    def fast_path_grammar(self) -> dict[str, Any]:
        return self.raw["fast_path_grammar"]

    def is_browser(self, bundle_id: str) -> bool:
        return bundle_id in self.app_classifications["browser_bundle_ids"]

    def is_excluded_app(self, bundle_id: str) -> bool:
        return bundle_id in self.app_classifications["excluded_bundle_ids"]

    def is_exclusive_per_app(self, bundle_id: str) -> bool:
        return bundle_id in self.app_classifications["exclusive_per_app_bundle_ids"]


def load_runtime_config(config_path: Path, schema_path: Path) -> RuntimeConfig:
    """Strictly load and schema-validate a runtime configuration JSON file."""
    if not schema_path.is_file():
        raise ConfigValidationError(f"Runtime config schema missing: {schema_path}")
    if not config_path.is_file():
        raise ConfigValidationError(f"Runtime config manifest missing: {config_path}")
    schema = json.loads(schema_path.read_text(encoding="utf-8"))
    data = json.loads(config_path.read_text(encoding="utf-8"))
    _validate_against_schema(data, schema)
    return RuntimeConfig(raw=data, source_path=config_path)


class SecurityPolicyStore:
    """Tamper-evident security policy loader & signer using HMAC-SHA256."""

    def __init__(self, policy_path: Path, schema_path: Path, mac_path: Path, keyring: PolicyKeyring) -> None:
        self.policy_path = policy_path
        self.schema_path = schema_path
        self.mac_path = mac_path
        self.keyring = keyring
        self._policy: dict[str, Any] | None = None
        self._integrity_ok: bool = False

    @property
    def integrity_verified(self) -> bool:
        return self._integrity_ok

    def _compute_mac(self, policy_bytes: bytes, key: bytes) -> str:
        return hmac.new(key, policy_bytes, hashlib.sha256).hexdigest()

    def sign_and_save(self, policy_data: dict[str, Any], *, boss_confirmed: bool = False) -> None:
        """Validate, persist, and MAC-sign a security policy.

        Modifications require explicit `boss_confirmed=True`.
        """
        if not boss_confirmed:
            raise PermissionError("Security policy modifications require explicit Boss confirmation.")
        schema = json.loads(self.schema_path.read_text(encoding="utf-8"))
        _validate_against_schema(policy_data, schema)
        key = self.keyring.get_key()
        if key is None:
            key = secrets.token_bytes(32)
            self.keyring.set_key(key)
        canonical = _canonical_json(policy_data)
        self.policy_path.parent.mkdir(parents=True, exist_ok=True)
        self.policy_path.write_text(json.dumps(policy_data, indent=2) + "\n", encoding="utf-8")
        digest = self._compute_mac(canonical, key)
        self.mac_path.write_text(digest + "\n", encoding="utf-8")
        self._policy = policy_data
        self._integrity_ok = True

    def load_and_verify(self) -> dict[str, Any]:
        """Validate schema AND verify HMAC-SHA256 integrity. Fails closed on any mismatch."""
        self._integrity_ok = False
        if not self.schema_path.is_file():
            raise ConfigValidationError(f"Security policy schema missing: {self.schema_path}")
        if not self.policy_path.is_file():
            raise PolicyTamperError(f"Security policy file missing: {self.policy_path}")
        if not self.mac_path.is_file():
            raise PolicyTamperError(f"Security policy signature missing: {self.mac_path}")
        key = self.keyring.get_key()
        if key is None:
            raise PolicyTamperError("Security policy integrity key missing from keyring.")

        schema = json.loads(self.schema_path.read_text(encoding="utf-8"))
        data = json.loads(self.policy_path.read_text(encoding="utf-8"))
        _validate_against_schema(data, schema)

        canonical = _canonical_json(data)
        expected = self._compute_mac(canonical, key)
        actual = self.mac_path.read_text(encoding="utf-8").strip()
        if not hmac.compare_digest(expected, actual):
            self._policy = None
            raise PolicyTamperError(
                "Security policy integrity check FAILED (HMAC mismatch). "
                "Privileged vault and lockdown operations are locked until Boss re-verifies."
            )
        self._policy = data
        self._integrity_ok = True
        return data

    def require_verified(self) -> dict[str, Any]:
        """Re-verify integrity before every privileged operation."""
        return self.load_and_verify()

    def is_lockdown_authorized(self, target_app: str, action_class: str) -> dict[str, Any] | None:
        policy = self.require_verified()
        for rule in policy["lockdown_policies"]:
            if rule["target_app"] == target_app and rule["action_class"] == action_class:
                return rule
        return None

    def is_tier2_preauthorized(self, secret_handle: str, trusted_app: str, origin: str, field_locator: str) -> bool:
        policy = self.require_verified()
        for rule in policy["vault_tier2_allowlist"]:
            if (
                rule["secret_handle"] == secret_handle
                and rule["trusted_app"] == trusted_app
                and rule["origin"] == origin
                and rule["field_locator"] == field_locator
            ):
                return True
        return False

    def trusted_app_entry(self, bundle_id: str) -> dict[str, Any] | None:
        policy = self.require_verified()
        for app in policy["trusted_apps"]:
            if app["bundle_id"] == bundle_id:
                return app
        return None
