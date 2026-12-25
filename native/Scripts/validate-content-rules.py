#!/usr/bin/env python3
"""
Offline WebKit WKContentRuleList validator and SHA-256 manifest generator for Sequoia Browser.
Zero network access. Validates rule schema, WebKit rule limits, and manifest integrity.
"""
import hashlib
import json
import pathlib
import sys


ALLOWED_ACTION_TYPES = {
    "block",
    "block-cookies",
    "css-display-none",
    "ignore-previous-rules",
    "make-https",
}
ALLOWED_LOAD_TYPES = {"first-party", "third-party"}
ALLOWED_RESOURCE_TYPES = {
    "document",
    "image",
    "style-sheet",
    "script",
    "font",
    "raw",
    "svg-document",
    "media",
    "popup",
    "ping",
    "fetch",
    "websocket",
    "other",
}
WEBKIT_MAX_RULES = 150_000


def sha256_file(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def validate_rules_file(path: pathlib.Path) -> tuple[int, str]:
    raw = path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    try:
        rules = json.loads(raw.decode("utf-8"))
    except Exception as exc:
        raise SystemExit(f"ERROR: {path} is not valid UTF-8 JSON: {exc}")

    if not isinstance(rules, list) or not rules:
        raise SystemExit(f"ERROR: {path} must be a non-empty JSON array of WebKit rules")
    if len(rules) > WEBKIT_MAX_RULES:
        raise SystemExit(f"ERROR: {path} has {len(rules)} rules (WebKit max {WEBKIT_MAX_RULES})")

    for idx, rule in enumerate(rules):
        if not isinstance(rule, dict):
            raise SystemExit(f"ERROR: {path}[{idx}] must be an object")
        trigger = rule.get("trigger")
        action = rule.get("action")
        if not isinstance(trigger, dict) or not isinstance(action, dict):
            raise SystemExit(f"ERROR: {path}[{idx}] missing trigger or action object")
        url_filter = trigger.get("url-filter")
        if not isinstance(url_filter, str) or not url_filter:
            raise SystemExit(f"ERROR: {path}[{idx}] missing non-empty trigger.url-filter")
        if "load-type" in trigger:
            lt = trigger["load-type"]
            if not isinstance(lt, list) or not set(lt).issubset(ALLOWED_LOAD_TYPES):
                raise SystemExit(f"ERROR: {path}[{idx}] invalid load-type: {lt}")
        if "resource-type" in trigger:
            rt = trigger["resource-type"]
            if not isinstance(rt, list) or not set(rt).issubset(ALLOWED_RESOURCE_TYPES):
                raise SystemExit(f"ERROR: {path}[{idx}] invalid resource-type: {rt}")
        if "if-domain" in trigger and "unless-domain" in trigger:
            raise SystemExit(f"ERROR: {path}[{idx}] cannot specify both if-domain and unless-domain")
        action_type = action.get("type")
        if action_type not in ALLOWED_ACTION_TYPES:
            raise SystemExit(f"ERROR: {path}[{idx}] unsupported action.type: {action_type}")
        if action_type == "css-display-none":
            selector = action.get("selector")
            if not isinstance(selector, str) or not selector.strip():
                raise SystemExit(f"ERROR: {path}[{idx}] css-display-none requires non-empty selector")

    return len(rules), digest


def main() -> int:
    repo_root = pathlib.Path(__file__).resolve().parents[2]
    cb_dir = repo_root / "native" / "Resources" / "ContentBlockers"
    primary = cb_dir / "sequoia-default-rules.json"
    fallback = cb_dir / "sequoia-fallback-rules.json"
    manifest_path = cb_dir / "sequoia-rules-manifest.json"

    primary_count, primary_sha = validate_rules_file(primary)
    fallback_count, fallback_sha = validate_rules_file(fallback)

    if "--write-manifest" in sys.argv:
        manifest = {
            "identifier": "local.sequoia.browser.content-blocker.default",
            "version": "1.0.0",
            "license": "MIT (Independently authored Sequoia Browser ruleset)",
            "primaryResource": "sequoia-default-rules.json",
            "primaryRuleCount": primary_count,
            "primarySha256": primary_sha,
            "fallbackIdentifier": "local.sequoia.browser.content-blocker.fallback",
            "fallbackResource": "sequoia-fallback-rules.json",
            "fallbackRuleCount": fallback_count,
            "fallbackSha256": fallback_sha,
        }
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(f"WROTE_MANIFEST primary_rules={primary_count} primary_sha256={primary_sha} fallback_rules={fallback_count} fallback_sha256={fallback_sha}")
        return 0

    if not manifest_path.exists():
        raise SystemExit(f"ERROR: Missing manifest {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("primarySha256") != primary_sha:
        raise SystemExit(f"ERROR: primarySha256 mismatch: manifest={manifest.get('primarySha256')} actual={primary_sha}")
    if manifest.get("fallbackSha256") != fallback_sha:
        raise SystemExit(f"ERROR: fallbackSha256 mismatch: manifest={manifest.get('fallbackSha256')} actual={fallback_sha}")
    if manifest.get("primaryRuleCount") != primary_count:
        raise SystemExit(f"ERROR: primaryRuleCount mismatch")
    if manifest.get("fallbackRuleCount") != fallback_count:
        raise SystemExit(f"ERROR: fallbackRuleCount mismatch")

    print(f"VALID_CONTENT_RULES primary_rules={primary_count} primary_sha256={primary_sha} fallback_rules={fallback_count} fallback_sha256={fallback_sha}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
