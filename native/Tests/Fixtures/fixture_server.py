#!/usr/bin/env python3
"""Zero-dependency loopback HTTP fixture server for Sequoia Browser integration tests.

Starts TWO independent HTTP/1.1 servers strictly bound to 127.0.0.1 on OS-allocated
ephemeral ports (port 0) representing Origin A and Origin B. Writes a JSON readiness
file (when --ready-file is passed), prints both actual URLs to stdout, and shuts down
cleanly on SIGTERM / SIGINT.
"""

from __future__ import annotations

import argparse
import html
import json
import math
import os
import signal
import struct
import sys
import threading
import time
import urllib.parse
import uuid
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any


def escape_js_string(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("'", "\\'")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("<", "\\u003C")
        .replace(">", "\\u003E")
        .replace("\u2028", "\\u2028")
        .replace("\u2029", "\\u2029")
    )


def json_for_script(value: Any) -> str:
    return json.dumps(value).replace("<", "\\u003C").replace(">", "\\u003E")


def sanitize_cookie_value(value: str) -> str:
    return urllib.parse.quote(value, safe="-._~")


def validate_loopback_origin(raw: str | None) -> str:
    """Validates an optional loopback origin (`http://127.0.0.1:<port>` or `http://localhost:<port>`)."""
    if not raw:
        return ""
    parsed = urllib.parse.urlsplit(raw.strip())
    if parsed.scheme != "http":
        return ""
    if parsed.hostname not in ("127.0.0.1", "localhost"):
        return ""
    if parsed.port is None:
        return ""
    return f"http://{parsed.hostname}:{parsed.port}"


def validate_safe_redirect(raw: str | None) -> str | None:
    """Allows only relative `/` paths or loopback `http://127.0.0.1:<port>/...` URLs."""
    if not raw:
        return None
    candidate = raw.strip()
    if candidate.startswith("/") and not candidate.startswith("//"):
        return candidate
    parsed = urllib.parse.urlsplit(candidate)
    if parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost") and parsed.port is not None:
        return candidate
    return None


def build_silent_wav_bytes(duration_seconds: float = 2.0, sample_rate: int = 8000) -> bytes:
    """Builds a valid uncompressed 8-bit mono PCM silent WAV buffer (zero external dependencies)."""
    num_samples = int(duration_seconds * sample_rate)
    num_channels = 1
    bits_per_sample = 8
    byte_rate = sample_rate * num_channels * (bits_per_sample // 8)
    block_align = num_channels * (bits_per_sample // 8)
    data_size = num_samples * block_align
    riff_size = 36 + data_size

    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        riff_size,
        b"WAVE",
        b"fmt ",
        16,
        1,  # PCM
        num_channels,
        sample_rate,
        byte_rate,
        block_align,
        bits_per_sample,
        b"data",
        data_size,
    )
    # 8-bit unsigned PCM silence is 0x80.
    return header + (b"\x80" * data_size)


def build_sample_sine_wav_bytes(
    duration_seconds: float = 2.0,
    sample_rate: int = 8000,
    frequency_hz: float = 440.0,
) -> bytes:
    """Builds a valid 16-bit mono PCM WAV with a 440 Hz sine wave (zero external dependencies)."""
    num_samples = int(duration_seconds * sample_rate)
    num_channels = 1
    bits_per_sample = 16
    byte_rate = sample_rate * num_channels * (bits_per_sample // 8)
    block_align = num_channels * (bits_per_sample // 8)
    data_size = num_samples * block_align
    riff_size = 36 + data_size

    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        riff_size,
        b"WAVE",
        b"fmt ",
        16,
        1,  # PCM
        num_channels,
        sample_rate,
        byte_rate,
        block_align,
        bits_per_sample,
        b"data",
        data_size,
    )
    two_pi_f = 2.0 * math.pi * frequency_hz / float(sample_rate)
    samples = bytearray(data_size)
    for idx in range(num_samples):
        sample = int(6000.0 * math.sin(two_pi_f * idx))
        struct.pack_into("<h", samples, idx * 2, sample)
    return header + bytes(samples)


SILENT_WAV_BYTES = build_silent_wav_bytes()
SAMPLE_SINE_WAV_BYTES = build_sample_sine_wav_bytes()

# Minimal valid 1x1 transparent RGBA PNG (68 bytes, verified CRC32).
ONE_BY_ONE_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
    b"\x00\x00\x00\x0bIDATx\x9cc`\x00\x02\x00\x00\x05\x00\x01z^\xab?"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class OriginState:
    def __init__(self, label: str) -> None:
        self.label = label
        self._lock = threading.Lock()
        self._requests: dict[str, int] = {}
        self._total_requests: int = 0
        self._post_submissions: int = 0
        self._load_sequence: int = 0
        self._registered_media: dict[str, bytes] = {}

    def register_media(self, name: str, data: bytes) -> None:
        with self._lock:
            self._registered_media[name] = data

    def registered_media(self, name: str) -> bytes | None:
        with self._lock:
            return self._registered_media.get(name)

    def record_request(self, method: str, raw_path: str) -> tuple[int, int, str, int]:
        with self._lock:
            self._total_requests += 1
            self._requests[raw_path] = self._requests.get(raw_path, 0) + 1
            self._load_sequence += 1
            if method == "POST" and raw_path in ("/form-submit", "/auth/idp/submit"):
                self._post_submissions += 1
            slug = raw_path.strip("/").replace("/", "-") or "home"
            load_id = f"{slug}-{self._load_sequence}-{uuid.uuid4().hex[:8]}"
            return (
                self._requests[raw_path],
                self._total_requests,
                load_id,
                self._post_submissions,
            )

    def stats(self) -> dict[str, Any]:
        with self._lock:
            return {
                "requests": dict(self._requests),
                "totalRequests": self._total_requests,
                "postSubmissions": self._post_submissions,
            }

    def reset(self) -> None:
        with self._lock:
            self._requests.clear()
            self._total_requests = 0
            self._post_submissions = 0


class FixtureHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, label: str, shutdown_event: threading.Event) -> None:
        self.origin_state = OriginState(label=label)
        self.shutdown_event = shutdown_event
        super().__init__(("127.0.0.1", 0), FixtureRequestHandler)

    @property
    def base_url(self) -> str:
        host, port = self.server_address[:2]
        return f"http://{host}:{port}"


class FixtureRequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server: FixtureHTTPServer  # type: ignore[assignment]

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress noisy per-request stderr logs during XCTest runs.
        return

    def do_GET(self) -> None:
        self._handle_request("GET")

    def do_POST(self) -> None:
        self._handle_request("POST")

    def do_HEAD(self) -> None:
        self._handle_request("HEAD")

    def _parse_cookies(self) -> dict[str, str]:
        raw_cookie = self.headers.get("Cookie", "")
        if not raw_cookie:
            return {}
        jar: SimpleCookie[str] = SimpleCookie()
        try:
            jar.load(raw_cookie)
        except Exception:
            return {}
        return {k: v.value for k, v in jar.items()}

    def _handle_request(self, method: str) -> None:
        raw_target = self.path
        if "?" in raw_target:
            raw_path, raw_query = raw_target.split("?", 1)
        else:
            raw_path, raw_query = raw_target, ""

        query_params = urllib.parse.parse_qs(raw_query, keep_blank_values=True)

        body_bytes = b""
        body_str = ""
        content_length_raw = self.headers.get("Content-Length")
        if content_length_raw:
            try:
                content_length = max(0, int(content_length_raw))
            except ValueError:
                content_length = 0
            if content_length > 0:
                body_bytes = self.rfile.read(min(content_length, 2 * 1024 * 1024))
                body_str = body_bytes.decode("utf-8", errors="replace")

        state = self.server.origin_state

        # Control endpoints do not pollute page request counters.
        if raw_path.startswith("/__register-media/") and method == "POST":
            media_name = raw_path[len("/__register-media/") :]
            if media_name not in ("sample-16x9.mp4", "sample-9x16.mp4"):
                payload = json.dumps({"ok": False, "error": "unsupported media key"}).encode("utf-8")
                self._send_bytes(
                    400,
                    payload,
                    content_type="application/json; charset=utf-8",
                    head_only=False,
                )
                return
            state.register_media(media_name, body_bytes)
            payload = json.dumps({"ok": True, "bytes": len(body_bytes)}).encode("utf-8")
            self._send_bytes(
                200,
                payload,
                content_type="application/json; charset=utf-8",
                head_only=False,
            )
            return

        if raw_path == "/__stats":
            payload = json.dumps(state.stats()).encode("utf-8")
            self._send_bytes(
                200,
                payload,
                content_type="application/json; charset=utf-8",
                head_only=(method == "HEAD"),
            )
            return

        if raw_path == "/__reset":
            state.reset()
            payload = json.dumps({"ok": True}).encode("utf-8")
            self._send_bytes(
                200,
                payload,
                content_type="application/json; charset=utf-8",
                head_only=(method == "HEAD"),
            )
            return

        path_count, total_count, load_id, post_count = state.record_request(method, raw_path)
        label = state.label
        head_only = method == "HEAD"

        # MARK: Existing Phases 1–3 Routes (Preserved Verbatim)

        if raw_path == "/":
            self._send_html(self._render_home(label, path_count, total_count, load_id), head_only=head_only)
            return

        if raw_path == "/page-a":
            self._send_html(
                self._render_scrollable(label, "Fixture Page A", "Page A", path_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/page-b":
            self._send_html(
                self._render_scrollable(label, "Fixture Page B", "Page B", path_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/redirect":
            location = "/redirect-target?from=redirect#done"
            doc = (
                "<!doctype html><html lang='en'><head><meta charset='utf-8'>"
                "<title>Redirecting</title></head>"
                f"<body><p>Redirecting to <a href='{location}'>{location}</a></p></body></html>"
            )
            self._send_bytes(
                302,
                doc.encode("utf-8"),
                content_type="text/html; charset=utf-8",
                extra_headers=[("Location", location)],
                head_only=head_only,
            )
            return

        if raw_path == "/redirect-target":
            self._send_html(
                self._render_redirect_target(label, raw_target, raw_query, path_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/storage":
            self._send_html(self._render_storage(label, load_id), head_only=head_only)
            return

        if raw_path == "/popup-opener":
            self._send_html(self._render_popup_opener(label, load_id), head_only=head_only)
            return

        if raw_path == "/popup-target":
            self._send_html(self._render_popup_target(label, load_id), head_only=head_only)
            return

        if raw_path == "/form-post":
            self._send_html(self._render_form_post(label, post_count, load_id), head_only=head_only)
            return

        if raw_path == "/form-submit":
            self._send_html(
                self._render_form_submit(label, method, body_str, post_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/download/sample.txt":
            payload = (
                f"Sequoia Browser benign sample download payload.\n"
                f"Origin: {label}\n"
                f"Deterministic fixture content.\n"
            ).encode("utf-8")
            self._send_bytes(
                200,
                payload,
                content_type="text/plain; charset=utf-8",
                extra_headers=[("Content-Disposition", 'attachment; filename="sample.txt"')],
                head_only=head_only,
            )
            return

        if raw_path == "/download/unsafe-name":
            payload = (
                f"Sequoia Browser benign unsafe-filename sanitization fixture.\n"
                f"Origin: {label}\n"
            ).encode("utf-8")
            self._send_bytes(
                200,
                payload,
                content_type="text/plain; charset=utf-8",
                extra_headers=[("Content-Disposition", 'attachment; filename="../../evil.txt"')],
                head_only=head_only,
            )
            return

        if raw_path == "/download/slow.txt":
            self._send_slow_download(head_only=head_only)
            return

        if raw_path == "/find-page":
            self._send_html(self._render_find_page(label, load_id), head_only=head_only)
            return

        if raw_path == "/favicon.ico":
            self._send_bytes(204, b"", content_type=None, head_only=True)
            return

        if (
            raw_path == "/a%20b"
            or raw_path.startswith("/a%20b/")
            or raw_path == "/echo-path"
            or raw_path.startswith("/echo-path/")
        ):
            self._send_html(
                self._render_echo_path(label, raw_target, raw_path, raw_query, path_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path.startswith("/private-canary/"):
            raw_token = raw_path[len("/private-canary/") :]
            decoded_token = urllib.parse.unquote(raw_token)
            safe_cookie = sanitize_cookie_value(decoded_token)
            self._send_html(
                self._render_private_canary(label, decoded_token, load_id),
                extra_headers=[("Set-Cookie", f"sequoia_canary={safe_cookie}; Path=/; SameSite=Lax")],
                head_only=head_only,
            )
            return

        # MARK: Phase 3.1 Routes (A41, A42, A43, A44, A45, A33, A49)

        # A41 — Browser Identity Echo
        if raw_path == "/echo-ua":
            ua = self.headers.get("User-Agent", "")
            self._send_html(self._render_echo_ua(label, ua, load_id), head_only=head_only)
            return

        # A42 — OAuth Popup Lifecycle Fixtures
        if raw_path == "/auth/opener":
            idp_origin = validate_loopback_origin(query_params.get("idpOrigin", [None])[0])
            autoclose = query_params.get("autoclose", ["0"])[0] == "1"
            self._send_html(
                self._render_auth_opener(label, idp_origin, autoclose, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/direct":
            autoclose = query_params.get("autoclose", ["0"])[0] == "1"
            token = query_params.get("token", ["direct"])[0] or "direct"
            return_to = validate_safe_redirect(query_params.get("returnTo", [None])[0])
            if query_params.get("auto", [None])[0] == "complete":
                qs = urllib.parse.urlencode(
                    {k: v for k, v in [("token", token), ("autoclose", "1" if autoclose else "0"), ("returnTo", return_to or "")] if v}
                )
                self._send_redirect(302, f"/auth/idp/complete?{qs}", head_only=head_only)
                return
            self._send_html(
                self._render_auth_idp_direct(label, token, autoclose, return_to, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/login":
            autoclose = query_params.get("autoclose", ["0"])[0] == "1"
            token = query_params.get("token", ["login"])[0] or "login"
            return_to = validate_safe_redirect(query_params.get("returnTo", [None])[0])
            if query_params.get("chain", ["0"])[0] == "1":
                params = [("token", token), ("autoclose", "1" if autoclose else "0")]
                if return_to:
                    params.append(("returnTo", return_to))
                qs = urllib.parse.urlencode(params)
                self._send_redirect(302, f"/auth/idp/consent?{qs}", head_only=head_only)
                return
            self._send_html(
                self._render_auth_idp_login(label, token, autoclose, return_to, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/consent":
            autoclose = query_params.get("autoclose", ["0"])[0] == "1"
            token = query_params.get("token", ["consent"])[0] or "consent"
            return_to = validate_safe_redirect(query_params.get("returnTo", [None])[0])
            safe_token = sanitize_cookie_value(token)
            cookie_header = (
                "Set-Cookie",
                f"sequoia_auth_session=SYNTHETIC_OK_{safe_token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600",
            )
            params = [("token", token), ("autoclose", "1" if autoclose else "0")]
            if return_to:
                params.append(("returnTo", return_to))
            qs = urllib.parse.urlencode(params)
            self._send_redirect(
                302,
                f"/auth/idp/complete?{qs}",
                extra_headers=[cookie_header],
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/submit":
            if method != "POST":
                self._send_html(
                    self._render_auth_idp_submit_get(label, post_count, load_id),
                    head_only=head_only,
                )
                return
            form_data = urllib.parse.parse_qs(body_str, keep_blank_values=True)
            token = form_data.get("token", query_params.get("token", ["post"]))[0] or "post"
            autoclose = form_data.get("autoclose", query_params.get("autoclose", ["0"]))[0] == "1"
            raw_return = form_data.get("returnTo", query_params.get("returnTo", [None]))[0]
            return_to = validate_safe_redirect(raw_return)
            safe_token = sanitize_cookie_value(token)
            cookie_header = (
                "Set-Cookie",
                f"sequoia_auth_session=SYNTHETIC_OK_{safe_token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600",
            )
            if return_to:
                destination = return_to
            else:
                qs = urllib.parse.urlencode({"token": token, "autoclose": "1" if autoclose else "0"})
                destination = f"/auth/idp/complete?{qs}"
            self._send_redirect(
                303,
                destination,
                extra_headers=[cookie_header],
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/complete":
            autoclose = query_params.get("autoclose", ["0"])[0] == "1"
            token = query_params.get("token", ["complete"])[0] or "complete"
            cookies = self._parse_cookies()
            extra_headers: list[tuple[str, str]] = []
            if "sequoia_auth_session" not in cookies:
                safe_token = sanitize_cookie_value(token)
                extra_headers.append(
                    (
                        "Set-Cookie",
                        f"sequoia_auth_session=SYNTHETIC_OK_{safe_token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600",
                    )
                )
            self._send_html(
                self._render_auth_idp_complete(label, token, autoclose, load_id),
                extra_headers=extra_headers,
                head_only=head_only,
            )
            return

        if raw_path == "/auth/idp/cancel":
            autoclose = query_params.get("autoclose", ["1"])[0] != "0"
            self._send_html(
                self._render_auth_idp_cancel(label, autoclose, load_id),
                head_only=head_only,
            )
            return

        # A43 & A44 — Multi-Origin Cookie Persistence & Redirect Chains
        if raw_path == "/auth/session-check":
            cookies = self._parse_cookies()
            session_val = cookies.get("sequoia_auth_session", "")
            self._send_html(
                self._render_auth_session_check(label, session_val, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/logout":
            next_target = validate_safe_redirect(query_params.get("next", ["/auth/session-check"])[0])
            destination = next_target or "/auth/session-check"
            clear_cookie = (
                "Set-Cookie",
                "sequoia_auth_session=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0",
            )
            self._send_redirect(
                302,
                destination,
                extra_headers=[clear_cookie],
                head_only=head_only,
            )
            return

        if raw_path == "/auth/fullpage-start":
            idp_origin = validate_loopback_origin(query_params.get("idpOrigin", [None])[0])
            token = query_params.get("token", ["fullpage"])[0] or "fullpage"
            client_callback = f"{self.server.base_url}/auth/fullpage-callback?{urllib.parse.urlencode({'token': token})}"
            idp_query = urllib.parse.urlencode({"token": token, "returnTo": client_callback})
            destination = f"{idp_origin}/auth/idp/login?{idp_query}"
            self._send_redirect(302, destination, head_only=head_only)
            return

        if raw_path == "/auth/fullpage-callback":
            token = query_params.get("token", ["fullpage"])[0] or "fullpage"
            safe_token = sanitize_cookie_value(token)
            cookie_header = (
                "Set-Cookie",
                f"sequoia_auth_session=SYNTHETIC_OK_{safe_token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600",
            )
            self._send_redirect(
                302,
                "/dashboard",
                extra_headers=[cookie_header],
                head_only=head_only,
            )
            return

        if raw_path == "/dashboard":
            cookies = self._parse_cookies()
            session_val = cookies.get("sequoia_auth_session", "")
            self._send_html(
                self._render_dashboard(label, session_val, path_count, load_id),
                head_only=head_only,
            )
            return

        # A45 — Synthetic Auth-Secret Callback Canaries
        if raw_path == "/oauth/callback":
            if query_params.get("redirect", [None])[0] == "dashboard":
                self._send_redirect(302, "/dashboard", head_only=head_only)
                return
            sensitive_title = query_params.get("sensitiveTitle", ["0"])[0] == "1"
            self._send_html(
                self._render_oauth_callback(label, raw_target, raw_query, sensitive_title, load_id),
                head_only=head_only,
            )
            return

        # A33 — Silent HTML5 Media Playback Continuity Fixture
        if raw_path == "/silent.wav":
            self._send_wav_with_range(head_only=head_only)
            return

        if raw_path == "/media-continuity":
            self._send_html(
                self._render_media_continuity(label, path_count, load_id),
                head_only=head_only,
            )
            return

        # A49 & Phase 4 — Unsolicited Sign-In Prompt vs Intentional Login
        if raw_path == "/auth/prompt-vs-button":
            idp_origin = validate_loopback_origin(query_params.get("idpOrigin", [None])[0])
            self._send_html(
                self._render_auth_prompt_vs_button(label, idp_origin, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/unsolicited-prompt-frame":
            self._send_html(
                self._render_unsolicited_prompt_frame(label, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/auth/intentional-login":
            self._send_bytes(
                200,
                b'{"ok":true}',
                content_type="application/json; charset=utf-8",
                head_only=head_only,
            )
            return

        # MARK: Phase 4 Content Blocking & Redirect Fixtures

        if raw_path in ("/blocked-tracker/pixel.png", "/allowed/image.png"):
            self._send_bytes(
                200,
                ONE_BY_ONE_PNG_BYTES,
                content_type="image/png",
                head_only=head_only,
            )
            return

        if raw_path == "/ads/blocked-banner.js":
            self._send_bytes(
                200,
                b"window.__sequoiaBlockedBannerLoaded = true;\n",
                content_type="application/javascript; charset=utf-8",
                head_only=head_only,
            )
            return

        if raw_path == "/tracker/unsolicited-auth-prompt.js":
            self._send_bytes(
                200,
                b"window.__unsolicitedPromptLoaded = true;\n",
                content_type="application/javascript; charset=utf-8",
                head_only=head_only,
            )
            return

        if raw_path == "/phase4/blocking-page":
            self._send_html(
                self._render_phase4_blocking_page(label, path_count, load_id),
                head_only=head_only,
            )
            return

        if raw_path == "/phase4/redirect-to-other":
            raw_target_param = query_params.get("target", [None])[0]
            destination = validate_safe_redirect(raw_target_param) or "/phase4/blocking-page"
            self._send_redirect(302, destination, head_only=head_only)
            return

        # MARK: Phase 5 Media Bridge & Hibernation Fixtures

        if raw_path == "/media/sample.wav":
            self._send_wav_with_range(SAMPLE_SINE_WAV_BYTES, head_only=head_only)
            return

        if raw_path == "/phase5/audio-page":
            custom_title = query_params.get("title", ["Sequoia Fixture Track"])[0] or "Sequoia Fixture Track"
            self._send_html(
                self._render_phase5_audio_page(
                    label=label,
                    title=custom_title,
                    path_count=path_count,
                    load_id=load_id,
                    show_controls=True,
                ),
                head_only=head_only,
            )
            return

        if raw_path == "/phase5/private-audio-page":
            self._send_html(
                self._render_phase5_audio_page(
                    label=label,
                    title="CANARY_PRIVATE_MEDIA_773",
                    path_count=path_count,
                    load_id=load_id,
                    show_controls=False,
                ),
                head_only=head_only,
            )
            return

        # MARK: Phase 5.1 Automatic Floating Video Fixtures

        if raw_path in ("/media/sample-16x9.mp4", "/media/sample-9x16.mp4"):
            media_name = raw_path[len("/media/") :]
            media_data = state.registered_media(media_name)
            if media_data is None:
                self._send_bytes(
                    404,
                    b"Video fixture not registered",
                    content_type="text/plain; charset=utf-8",
                    head_only=head_only,
                )
                return
            self._send_media_with_range(media_data, content_type="video/mp4", head_only=head_only)
            return

        if raw_path == "/phase51/youtube-watch":
            is_portrait = query_params.get("portrait", ["0"])[0] == "1"
            autoplay_preview = query_params.get("autoplayPreview", ["0"])[0] == "1"
            raw_video = query_params.get("video", [None])[0]
            video_src = (
                validate_safe_redirect(raw_video)
                if raw_video
                else ("/media/sample-9x16.mp4" if is_portrait else "/media/sample-16x9.mp4")
            ) or "/media/sample-16x9.mp4"
            custom_title = query_params.get("title", ["Sequoia YouTube Fixture Video"])[0] or "Sequoia YouTube Fixture Video"
            self._send_html(
                self._render_phase51_youtube_watch(
                    label=label,
                    title=custom_title,
                    video_src=video_src,
                    is_portrait=is_portrait,
                    autoplay_preview=autoplay_preview,
                    path_count=path_count,
                    load_id=load_id,
                    is_live=False,
                ),
                head_only=head_only,
            )
            return

        if raw_path == "/phase51/live-video":
            video_src = validate_safe_redirect(query_params.get("video", [None])[0]) or "/media/sample-16x9.mp4"
            custom_title = query_params.get("title", ["Sequoia Live Stream Fixture"])[0] or "Sequoia Live Stream Fixture"
            self._send_html(
                self._render_phase51_youtube_watch(
                    label=label,
                    title=custom_title,
                    video_src=video_src,
                    is_portrait=False,
                    autoplay_preview=False,
                    path_count=path_count,
                    load_id=load_id,
                    is_live=True,
                ),
                head_only=head_only,
            )
            return

        if raw_path == "/phase51/html5-video":
            is_portrait = query_params.get("portrait", ["0"])[0] == "1"
            raw_video = query_params.get("video", [None])[0]
            video_src = (
                validate_safe_redirect(raw_video)
                if raw_video
                else ("/media/sample-9x16.mp4" if is_portrait else "/media/sample-16x9.mp4")
            ) or "/media/sample-16x9.mp4"
            custom_title = query_params.get("title", ["Sequoia Generic HTML5 Video"])[0] or "Sequoia Generic HTML5 Video"
            self._send_html(
                self._render_phase51_html5_video(
                    label=label,
                    title=custom_title,
                    video_src=video_src,
                    is_portrait=is_portrait,
                    path_count=path_count,
                    load_id=load_id,
                ),
                head_only=head_only,
            )
            return

        if raw_path == "/phase51/decorative-preview":
            mode = query_params.get("mode", ["tiny"])[0] or "tiny"
            video_src = validate_safe_redirect(query_params.get("video", [None])[0]) or "/media/sample-16x9.mp4"
            self._send_html(
                self._render_phase51_decorative_preview(
                    label=label,
                    mode=mode,
                    video_src=video_src,
                    path_count=path_count,
                    load_id=load_id,
                ),
                head_only=head_only,
            )
            return

        doc = (
            "<!doctype html><html lang='en'><head><meta charset='utf-8'>"
            "<title>404 Not Found</title></head>"
            f"<body><h1>404 Not Found</h1><p id='missing-path'>{html.escape(raw_target)}</p></body></html>"
        )
        self._send_html(doc, status=404, head_only=head_only)

    # MARK: - Response Senders

    def _send_redirect(
        self,
        status: int,
        location: str,
        extra_headers: list[tuple[str, str]] | None = None,
        head_only: bool = False,
    ) -> None:
        headers: list[tuple[str, str]] = [("Location", location)]
        if extra_headers:
            headers.extend(extra_headers)
        esc_loc = html.escape(location)
        doc = (
            "<!doctype html><html lang='en'><head><meta charset='utf-8'>"
            "<title>Redirecting</title></head>"
            f"<body><p>Redirecting to <a href='{esc_loc}'>{esc_loc}</a></p></body></html>"
        )
        self._send_bytes(
            status,
            doc.encode("utf-8"),
            content_type="text/html; charset=utf-8",
            extra_headers=headers,
            head_only=head_only,
        )

    def _send_html(
        self,
        document: str,
        status: int = 200,
        extra_headers: list[tuple[str, str]] | None = None,
        head_only: bool = False,
    ) -> None:
        self._send_bytes(
            status,
            document.encode("utf-8"),
            content_type="text/html; charset=utf-8",
            extra_headers=extra_headers,
            head_only=head_only,
        )

    def _send_bytes(
        self,
        status: int,
        payload: bytes,
        content_type: str | None,
        extra_headers: list[tuple[str, str]] | None = None,
        head_only: bool = False,
    ) -> None:
        try:
            self.send_response(status)
            if content_type is not None:
                self.send_header("Content-Type", content_type)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            if extra_headers:
                for name, value in extra_headers:
                    self.send_header(name, value)
            self.end_headers()
            if not head_only and payload:
                self.wfile.write(payload)
            self.close_connection = True
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    def _send_wav_with_range(self, data: bytes = SILENT_WAV_BYTES, head_only: bool = False) -> None:
        self._send_media_with_range(data, content_type="audio/wav", head_only=head_only)

    def _send_media_with_range(self, data: bytes, content_type: str, head_only: bool = False) -> None:
        total = len(data)
        range_header = self.headers.get("Range")
        if range_header and range_header.startswith("bytes="):
            spec = range_header[len("bytes=") :].split(",", 1)[0].strip()
            parts = spec.split("-", 1)
            try:
                start = int(parts[0]) if parts[0] else 0
                end = int(parts[1]) if len(parts) > 1 and parts[1] else total - 1
            except ValueError:
                start, end = 0, total - 1
            start = max(0, min(start, total - 1))
            end = max(start, min(end, total - 1))
            chunk = data[start : end + 1]
            self._send_bytes(
                206,
                chunk,
                content_type=content_type,
                extra_headers=[
                    ("Accept-Ranges", "bytes"),
                    ("Content-Range", f"bytes {start}-{end}/{total}"),
                ],
                head_only=head_only,
            )
            return

        self._send_bytes(
            200,
            data,
            content_type=content_type,
            extra_headers=[("Accept-Ranges", "bytes")],
            head_only=head_only,
        )

    def _send_slow_download(self, head_only: bool) -> None:
        chunk_count = 40
        chunk_payload = b"A" * 1024
        total_length = chunk_count * len(chunk_payload)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Disposition", 'attachment; filename="slow-sample.txt"')
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(total_length))
            self.send_header("Connection", "close")
            self.end_headers()
            if not head_only:
                for idx in range(chunk_count):
                    if self.server.shutdown_event.is_set():
                        break
                    self.wfile.write(chunk_payload)
                    self.wfile.flush()
                    if idx < chunk_count - 1:
                        time.sleep(0.05)
            self.close_connection = True
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    # MARK: - HTML Renderers (Phases 1–3)

    def _render_home(self, label: str, path_count: int, total_count: int, load_id: str) -> str:
        esc_label = html.escape(label)
        esc_load = html.escape(load_id)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Fixture Home</title>
</head>
<body data-server-label="{esc_label}">
  <h1>Fixture Home</h1>
  <p>Server: <span id="server-label">{esc_label}</span></p>
  <p>Home requests: <span id="request-count">{path_count}</span></p>
  <p>Total requests: <span id="total-request-count">{total_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <nav>
    <ul>
      <li><a href="/page-a">Page A</a></li>
      <li><a href="/page-b">Page B</a></li>
      <li><a href="/redirect">Redirect</a></li>
      <li><a href="/a%20b?a=1&amp;b=2">Percent-Encoded Path</a></li>
      <li><a href="/echo-path/sample%20segment?k=v">Echo Path</a></li>
      <li><a href="/storage">Storage</a></li>
      <li><a href="/popup-opener">Popup Opener</a></li>
      <li><a href="/form-post">Form POST</a></li>
      <li><a href="/download/sample.txt">Download Sample</a></li>
      <li><a href="/download/unsafe-name">Download Unsafe Name</a></li>
      <li><a href="/find-page">Find Page</a></li>
      <li><a href="/echo-ua">Echo User-Agent</a></li>
      <li><a href="/auth/opener">OAuth Opener</a></li>
      <li><a href="/auth/session-check">Auth Session Check</a></li>
      <li><a href="/media-continuity">Media Continuity</a></li>
      <li><a href="/auth/prompt-vs-button">Prompt vs Button</a></li>
      <li><a href="/phase4/blocking-page">Phase 4 Blocking Page</a></li>
      <li><a href="/phase5/audio-page">Phase 5 Audio Page</a></li>
    </ul>
  </nav>
</body>
</html>
"""

    def _render_scrollable(
        self, label: str, title: str, heading: str, path_count: int, load_id: str
    ) -> str:
        esc_label = html.escape(label)
        esc_title = html.escape(title)
        esc_heading = html.escape(heading)
        esc_load = html.escape(load_id)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{esc_title}</title>
  <style>
    body {{ font-family: -apple-system, sans-serif; margin: 24px; }}
    #tall-spacer {{ height: 3000px; background: linear-gradient(#f5f5f5, #dcdcdc); }}
  </style>
</head>
<body data-server-label="{esc_label}">
  <h1>{esc_heading}</h1>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <label for="draft-field">Draft:</label>
  <input id="draft-field" name="draft" type="text" value="" autocomplete="off" />
  <div id="tall-spacer"></div>
  <p id="bottom-marker">End of {esc_heading}</p>
</body>
</html>
"""

    def _render_redirect_target(
        self, label: str, raw_target: str, raw_query: str, path_count: int, load_id: str
    ) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Redirect Target</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Redirect Target</h1>
  <p>Raw target: <span id="raw-target">{html.escape(raw_target)}</span></p>
  <p>Raw query: <span id="raw-query">{html.escape(raw_query)}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Window href: <span id="location-href"></span></p>
  <p>Window hash: <span id="location-hash"></span></p>
  <script>
    document.getElementById('location-href').textContent = window.location.href;
    document.getElementById('location-hash').textContent = window.location.hash;
  </script>
</body>
</html>
"""

    def _render_echo_path(
        self,
        label: str,
        raw_target: str,
        raw_path: str,
        raw_query: str,
        path_count: int,
        load_id: str,
    ) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Echo Path</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Echo Path</h1>
  <p>Raw target: <span id="raw-target">{html.escape(raw_target)}</span></p>
  <p>Raw path: <span id="raw-path">{html.escape(raw_path)}</span></p>
  <p>Raw query: <span id="raw-query">{html.escape(raw_query)}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>JS href: <span id="js-href"></span></p>
  <p>JS pathname: <span id="js-pathname"></span></p>
  <p>JS search: <span id="js-search"></span></p>
  <script>
    document.getElementById('js-href').textContent = window.location.href;
    document.getElementById('js-pathname').textContent = window.location.pathname;
    document.getElementById('js-search').textContent = window.location.search;
  </script>
</body>
</html>
"""

    def _render_storage(self, label: str, load_id: str) -> str:
        esc_label = html.escape(label)
        esc_load = html.escape(load_id)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Storage Fixture</title>
</head>
<body data-server-label="{esc_label}">
  <h1>Storage Fixture</h1>
  <p>Server: <span id="server-label">{esc_label}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <p>Origin: <span id="storage-origin"></span></p>
  <script>
    document.getElementById('storage-origin').textContent = window.location.origin;

    (function () {{
      const DB_NAME = 'sequoia_fixture_db';
      const STORE_NAME = 'kv';

      function openDB() {{
        return new Promise((resolve, reject) => {{
          const req = indexedDB.open(DB_NAME, 1);
          req.onupgradeneeded = () => {{
            const db = req.result;
            if (!db.objectStoreNames.contains(STORE_NAME)) {{
              db.createObjectStore(STORE_NAME);
            }}
          }};
          req.onsuccess = () => resolve(req.result);
          req.onerror = () => reject(req.error || new Error('IndexedDB open failed'));
        }});
      }}

      function setCookie(name, value) {{
        document.cookie = encodeURIComponent(name) + '=' + encodeURIComponent(value) + '; path=/; SameSite=Lax';
        return getCookie(name);
      }}

      function getCookie(name) {{
        const target = encodeURIComponent(name) + '=';
        const pairs = document.cookie ? document.cookie.split('; ') : [];
        for (const pair of pairs) {{
          if (pair.startsWith(target)) {{
            return decodeURIComponent(pair.slice(target.length));
          }}
        }}
        return null;
      }}

      function setLocal(key, value) {{
        window.localStorage.setItem(key, value);
        return window.localStorage.getItem(key);
      }}

      function getLocal(key) {{
        return window.localStorage.getItem(key);
      }}

      async function setIDB(key, value) {{
        const db = await openDB();
        return new Promise((resolve, reject) => {{
          const tx = db.transaction(STORE_NAME, 'readwrite');
          tx.objectStore(STORE_NAME).put(value, key);
          tx.oncomplete = () => {{ db.close(); resolve(value); }};
          tx.onerror = () => {{ db.close(); reject(tx.error || new Error('IndexedDB write failed')); }};
          tx.onabort = () => {{ db.close(); reject(tx.error || new Error('IndexedDB write aborted')); }};
        }});
      }}

      async function getIDB(key) {{
        const db = await openDB();
        return new Promise((resolve, reject) => {{
          const tx = db.transaction(STORE_NAME, 'readonly');
          const req = tx.objectStore(STORE_NAME).get(key);
          let result = null;
          req.onsuccess = () => {{ result = req.result === undefined ? null : req.result; }};
          tx.oncomplete = () => {{ db.close(); resolve(result); }};
          tx.onerror = () => {{ db.close(); reject(tx.error || new Error('IndexedDB read failed')); }};
          tx.onabort = () => {{ db.close(); reject(tx.error || new Error('IndexedDB read aborted')); }};
        }});
      }}

      async function writeAll(token) {{
        const cookie = setCookie('sequoia_cookie', token);
        const localStorageValue = setLocal('sequoia_ls', token);
        const indexedDBValue = await setIDB('sequoia_idb', token);
        return {{
          origin: window.location.origin,
          cookie: cookie,
          localStorage: localStorageValue,
          indexedDB: indexedDBValue
        }};
      }}

      async function readAll() {{
        const cookie = getCookie('sequoia_cookie');
        const localStorageValue = getLocal('sequoia_ls');
        const indexedDBValue = await getIDB('sequoia_idb');
        return {{
          origin: window.location.origin,
          cookie: cookie,
          localStorage: localStorageValue,
          indexedDB: indexedDBValue
        }};
      }}

      window.sequoiaStorage = {{
        setCookie,
        getCookie,
        allCookies: () => document.cookie,
        setLocal,
        getLocal,
        setIDB,
        getIDB,
        writeAll,
        readAll
      }};
    }})();
  </script>
</body>
</html>
"""

    def _render_popup_opener(self, label: str, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Popup Opener</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Popup Opener</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <button id="open-popup-btn" type="button">Open Popup via window.open</button>
  <a id="open-popup-link" target="_blank" rel="opener" href="/popup-target">Open Popup via Link</a>
  <script>
    window.lastOpenedPopup = null;
    window.openFixturePopup = function (path) {{
      window.lastOpenedPopup = window.open(path || '/popup-target', '_blank', 'width=640,height=480');
      return window.lastOpenedPopup !== null;
    }};
    document.getElementById('open-popup-btn').addEventListener('click', function () {{
      window.openFixturePopup('/popup-target');
    }});
  </script>
</body>
</html>
"""

    def _render_popup_target(self, label: str, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Popup Target</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Popup Target</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Has opener: <span id="has-opener"></span></p>
  <p>Opener origin: <span id="opener-origin"></span></p>
  <p>Popup origin: <span id="popup-origin"></span></p>
  <p>Cookies: <span id="popup-cookies"></span></p>
  <p>LocalStorage token: <span id="popup-local-token"></span></p>
  <script>
    window.getPopupState = function () {{
      const hasOpener = window.opener !== null;
      let openerOrigin = '';
      if (hasOpener) {{
        try {{
          openerOrigin = window.opener.location.origin;
        }} catch (err) {{
          openerOrigin = 'cross-origin';
        }}
      }}
      return {{
        hasOpener: hasOpener,
        openerOrigin: openerOrigin,
        origin: window.location.origin,
        cookies: document.cookie,
        localStorageToken: window.localStorage.getItem('sequoia_ls') || ''
      }};
    }};
    (function () {{
      const state = window.getPopupState();
      document.getElementById('has-opener').textContent = String(state.hasOpener);
      document.getElementById('opener-origin').textContent = state.openerOrigin;
      document.getElementById('popup-origin').textContent = state.origin;
      document.getElementById('popup-cookies').textContent = state.cookies;
      document.getElementById('popup-local-token').textContent = state.localStorageToken;
    }})();
  </script>
</body>
</html>
"""

    def _render_form_post(self, label: str, post_count: int, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Form POST Fixture</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Form POST Fixture</h1>
  <p>POST submissions so far: <span id="post-count">{post_count}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <form id="post-form" method="POST" action="/form-submit">
    <input id="payload-input" name="payload" type="text" value="sequoia-post-payload" />
    <button id="submit-btn" type="submit">Submit POST</button>
  </form>
</body>
</html>
"""

    def _render_form_submit(
        self, label: str, method: str, body_str: str, post_count: int, load_id: str
    ) -> str:
        title = "Form Submitted" if method == "POST" else "Form Submit GET"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{title}</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>{title}</h1>
  <p>Method: <span id="http-method">{html.escape(method)}</span></p>
  <p>POST submissions: <span id="post-count">{post_count}</span></p>
  <p>Submitted body: <span id="submitted-body">{html.escape(body_str)}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
</body>
</html>
"""

    def _render_find_page(self, label: str, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Find Fixture</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Find-in-Page Deterministic Fixture</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p id="p1">First occurrence of Sequoia needle alpha in this document.</p>
  <p id="p2">First occurrence of Sequoia needle beta for verification.</p>
  <p id="p3">Second occurrence of Sequoia needle alpha appears here.</p>
  <p id="p4">This paragraph holds the Unique phrase for exact single-match checks.</p>
  <p id="p5">Second occurrence of Sequoia needle beta is right here.</p>
  <p id="p6">Third and final Sequoia needle alpha concludes the fixture.</p>
</body>
</html>
"""

    def _render_private_canary(self, label: str, token: str, load_id: str) -> str:
        esc_token = html.escape(token)
        js_token = escape_js_string(token)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Private Canary {esc_token}</title>
  <meta name="description" content="Private Canary {esc_token}">
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Private Canary</h1>
  <p>Canary token: <span id="canary-token">{esc_token}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <script>
    (function () {{
      const token = "{js_token}";
      document.cookie = 'sequoia_canary=' + encodeURIComponent(token) + '; path=/; SameSite=Lax';
      window.localStorage.setItem('sequoia_canary', token);
    }})();
  </script>
</body>
</html>
"""

    # MARK: - HTML Renderers (Phase 3.1: A41, A42, A43, A44, A45, A33, A49)

    def _render_echo_ua(self, label: str, ua: str, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Echo User-Agent</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Echo User-Agent</h1>
  <pre id="ua">{html.escape(ua)}</pre>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <script id="ua-json" type="application/json">{json_for_script({"userAgent": ua})}</script>
  <script>
    window.__receivedUA = {json_for_script(ua)};
  </script>
</body>
</html>
"""

    def _render_auth_opener(
        self, label: str, idp_origin: str, autoclose: bool, load_id: str
    ) -> str:
        default_query = "?autoclose=1" if autoclose else ""
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic OAuth Opener</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic OAuth Opener</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Configured IdP Origin: <span id="idp-origin">{html.escape(idp_origin or "same-origin")}</span></p>
  <p>Auth Status: <span id="auth-status">idle</span></p>
  <pre id="auth-result"></pre>

  <div>
    <button id="btn-direct" type="button">Direct Popup</button>
    <button id="btn-blank-immediate" type="button">Blank Immediate Popup</button>
    <button id="btn-blank-delayed" type="button">Blank Delayed Popup</button>
    <button id="btn-redirect-chain" type="button">Redirect Chain Popup</button>
    <button id="btn-cancel" type="button">Cancel Popup</button>
  </div>

  <script>
    (function () {{
      const idpOrigin = {json_for_script(idp_origin)};
      const defaultQuery = {json_for_script(default_query)};
      window.__oauthMessage = null;
      window.__oauthMessageOrigin = null;
      window.__oauthMessages = [];
      window.__lastAuthPopup = null;

      window.addEventListener('message', function (event) {{
        window.__oauthMessage = event.data;
        window.__oauthMessageOrigin = event.origin;
        window.__oauthMessages.push({{ data: event.data, origin: event.origin }});
        document.getElementById('auth-result').textContent = JSON.stringify(event.data);
        document.getElementById('auth-status').textContent =
          (event.data && event.data.status) ? String(event.data.status) : 'received';
      }});

      function buildURL(path, extraQuery) {{
        const q = extraQuery !== undefined ? extraQuery : defaultQuery;
        if (!q) return idpOrigin + path;
        const sep = path.includes('?') ? '&' : '?';
        const cleanQ = q.startsWith('?') || q.startsWith('&') ? q.slice(1) : q;
        return idpOrigin + path + (cleanQ ? (sep + cleanQ) : '');
      }}

      window.openDirectAuthPopup = function (extraQuery) {{
        const w = window.open(buildURL('/auth/idp/direct', extraQuery), 'auth_direct', 'width=500,height=600');
        window.__lastAuthPopup = w;
        return w !== null;
      }};

      window.openBlankImmediateAuthPopup = function (extraQuery) {{
        const w = window.open('', 'auth_blank', 'width=500,height=600');
        window.__lastAuthPopup = w;
        if (w) {{
          w.location.href = buildURL('/auth/idp/login', extraQuery);
        }}
        return w !== null;
      }};

      window.openBlankDelayedAuthPopup = function (delayMs, extraQuery) {{
        const w = window.open('', 'auth_delayed', 'width=500,height=600');
        window.__lastAuthPopup = w;
        setTimeout(function () {{
          if (w && !w.closed) {{
            w.location.href = buildURL('/auth/idp/login', extraQuery);
          }}
        }}, typeof delayMs === 'number' ? delayMs : 120);
        return w !== null;
      }};

      window.openRedirectChainAuthPopup = function (extraQuery) {{
        const q = extraQuery ? ('chain=1&' + extraQuery.replace(/^[?&]/, '')) : (defaultQuery ? ('chain=1&' + defaultQuery.slice(1)) : 'chain=1');
        const w = window.open(buildURL('/auth/idp/login', q), 'auth_chain', 'width=500,height=600');
        window.__lastAuthPopup = w;
        return w !== null;
      }};

      window.openCancelAuthPopup = function (extraQuery) {{
        const w = window.open(buildURL('/auth/idp/cancel', extraQuery), 'auth_cancel', 'width=500,height=600');
        window.__lastAuthPopup = w;
        return w !== null;
      }};

      document.getElementById('btn-direct').addEventListener('click', function () {{ window.openDirectAuthPopup(); }});
      document.getElementById('btn-blank-immediate').addEventListener('click', function () {{ window.openBlankImmediateAuthPopup(); }});
      document.getElementById('btn-blank-delayed').addEventListener('click', function () {{ window.openBlankDelayedAuthPopup(120); }});
      document.getElementById('btn-redirect-chain').addEventListener('click', function () {{ window.openRedirectChainAuthPopup(); }});
      document.getElementById('btn-cancel').addEventListener('click', function () {{ window.openCancelAuthPopup(); }});
    }})();
  </script>
</body>
</html>
"""

    def _render_auth_idp_direct(
        self, label: str, token: str, autoclose: bool, return_to: str | None, load_id: str
    ) -> str:
        qs_complete = urllib.parse.urlencode(
            {k: v for k, v in [("token", token), ("autoclose", "1" if autoclose else "0")] if v}
        )
        qs_consent = urllib.parse.urlencode(
            {k: v for k, v in [("token", token), ("autoclose", "1" if autoclose else "0"), ("returnTo", return_to or "")] if v}
        )
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic IdP Direct</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic IdP Direct</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Has opener: <span id="has-opener"></span></p>
  <form id="idp-login-form" method="POST" action="/auth/idp/submit">
    <input type="hidden" name="token" value="{html.escape(token)}" />
    <input type="hidden" name="autoclose" value="{"1" if autoclose else "0"}" />
    <input type="hidden" name="returnTo" value="{html.escape(return_to or "")}" />
    <button id="idp-submit-btn" type="submit">Approve &amp; Sign In</button>
  </form>
  <p><a id="idp-consent-link" href="/auth/idp/consent?{html.escape(qs_consent)}">Consent Redirect Chain</a></p>
  <p><a id="idp-complete-link" href="/auth/idp/complete?{html.escape(qs_complete)}">Complete Directly</a></p>
  <p><a id="idp-cancel-link" href="/auth/idp/cancel">Cancel</a></p>
  <script>
    document.getElementById('has-opener').textContent = String(window.opener !== null);
  </script>
</body>
</html>
"""

    def _render_auth_idp_login(
        self, label: str, token: str, autoclose: bool, return_to: str | None, load_id: str
    ) -> str:
        qs_consent = urllib.parse.urlencode(
            {k: v for k, v in [("token", token), ("autoclose", "1" if autoclose else "0"), ("returnTo", return_to or "")] if v}
        )
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic IdP Login</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic IdP Login</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Has opener: <span id="has-opener"></span></p>
  <form id="idp-login-form" method="POST" action="/auth/idp/submit">
    <input id="idp-user" name="user" type="text" value="synthetic-tester" />
    <input type="hidden" name="token" value="{html.escape(token)}" />
    <input type="hidden" name="autoclose" value="{"1" if autoclose else "0"}" />
    <input type="hidden" name="returnTo" value="{html.escape(return_to or "")}" />
    <button id="idp-submit-btn" type="submit">Sign In</button>
  </form>
  <p><a id="idp-consent-link" href="/auth/idp/consent?{html.escape(qs_consent)}">Continue via Consent Redirect</a></p>
  <p><a id="idp-cancel-link" href="/auth/idp/cancel">Cancel Sign In</a></p>
  <script>
    document.getElementById('has-opener').textContent = String(window.opener !== null);
  </script>
</body>
</html>
"""

    def _render_auth_idp_submit_get(self, label: str, post_count: int, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>IdP Submit GET</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>IdP Submit GET</h1>
  <p>POST submissions: <span id="post-count">{post_count}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
</body>
</html>
"""

    def _render_auth_idp_complete(
        self, label: str, token: str, autoclose: bool, load_id: str
    ) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic IdP Complete</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic IdP Complete</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Token: <span id="auth-token">{html.escape(token)}</span></p>
  <p>Has opener: <span id="has-opener"></span></p>
  <p>Posted message: <span id="posted-message">false</span></p>
  <script>
    (function () {{
      const hasOpener = window.opener !== null;
      document.getElementById('has-opener').textContent = String(hasOpener);
      if (hasOpener) {{
        window.opener.postMessage({{
          status: 'ok',
          user: 'synthetic-tester',
          token: {json_for_script(token)},
          origin: window.location.origin
        }}, '*');
        document.getElementById('posted-message').textContent = 'true';
      }}
      if ({json_for_script(autoclose)}) {{
        setTimeout(function () {{ window.close(); }}, 50);
      }}
    }})();
  </script>
</body>
</html>
"""

    def _render_auth_idp_cancel(self, label: str, autoclose: bool, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic IdP Cancelled</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic IdP Cancelled</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Has opener: <span id="has-opener"></span></p>
  <script>
    (function () {{
      const hasOpener = window.opener !== null;
      document.getElementById('has-opener').textContent = String(hasOpener);
      if (hasOpener) {{
        window.opener.postMessage({{
          status: 'cancelled',
          error: 'access_denied',
          origin: window.location.origin
        }}, '*');
      }}
      if ({json_for_script(autoclose)}) {{
        setTimeout(function () {{ window.close(); }}, 50);
      }}
    }})();
  </script>
</body>
</html>
"""

    def _render_auth_session_check(self, label: str, session_val: str, load_id: str) -> str:
        status_text = f"AUTH=YES:{session_val}" if session_val else "AUTH=NO"
        esc_status = html.escape(status_text)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Session Check</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Session Check</h1>
  <p id="session-status">{esc_status}</p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
</body>
</html>
"""

    def _render_dashboard(
        self, label: str, session_val: str, path_count: int, load_id: str
    ) -> str:
        status_text = f"AUTH=YES:{session_val}" if session_val else "AUTH=NO"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Synthetic Dashboard</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Synthetic Dashboard</h1>
  <p id="session-status">{html.escape(status_text)}</p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
</body>
</html>
"""

    def _render_oauth_callback(
        self,
        label: str,
        raw_target: str,
        raw_query: str,
        sensitive_title: bool,
        load_id: str,
    ) -> str:
        title = "Bearer eyJhbGciOiJIUzI1NiJ9.CANARY" if sensitive_title else "OAuth Callback"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{html.escape(title)}</title>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>OAuth Callback</h1>
  <p>Raw target: <span id="callback-target">{html.escape(raw_target)}</span></p>
  <p>Raw query: <span id="callback-query">{html.escape(raw_query)}</span></p>
  <p>Fragment: <span id="callback-hash"></span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p><a id="continue-dashboard" href="/dashboard">Continue to Dashboard</a></p>
  <script>
    document.getElementById('callback-hash').textContent = window.location.hash;
  </script>
</body>
</html>
"""

    def _render_media_continuity(self, label: str, path_count: int, load_id: str) -> str:
        load_token = f"media-{load_id}"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Media Continuity Fixture</title>
  <style>
    body {{ font-family: -apple-system, sans-serif; margin: 24px; }}
    #tall-spacer {{ height: 3000px; background: linear-gradient(#f0f4f8, #d9e2ec); }}
  </style>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Media Continuity Fixture</h1>
  <p>Load Token: <span id="load-token">{html.escape(load_token)}</span></p>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <label for="draft">Draft:</label>
  <input id="draft" name="draft" type="text" value="" autocomplete="off" />
  <audio id="player" src="/silent.wav" loop muted playsinline autoplay preload="auto"></audio>
  <div id="tall-spacer"></div>
  <p id="bottom-marker">End of Media Continuity Fixture</p>
  <script>
    window.__loadToken = {json_for_script(load_token)};
    window.__isPlaying = function () {{
      const p = document.getElementById('player');
      return Boolean(p && !p.paused && !p.ended && p.readyState >= 2);
    }};
    window.__currentTime = function () {{
      const p = document.getElementById('player');
      return p ? p.currentTime : 0;
    }};
    window.__startPlayback = function () {{
      const p = document.getElementById('player');
      if (!p) return Promise.resolve(false);
      p.muted = true;
      return p.play().then(function () {{ return true; }}).catch(function () {{ return false; }});
    }};
  </script>
</body>
</html>
"""

    def _render_auth_prompt_vs_button(
        self, label: str, idp_origin: str, load_id: str
    ) -> str:
        login_href = f"{idp_origin}/auth/idp/login"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Prompt vs Button Fixture</title>
  <style>
    #unsolicited-signin-overlay {{
      position: fixed;
      top: 16px;
      right: 16px;
      width: 280px;
      border: 1px solid #cbd5e1;
      background: #ffffff;
      padding: 12px;
      box-shadow: 0 4px 12px rgba(0, 0, 0, 0.12);
    }}
  </style>
</head>
<body data-server-label="{html.escape(label)}">
  <h1>Third-Party App</h1>
  <p>Load ID: <span id="load-id">{html.escape(load_id)}</span></p>

  <div id="unsolicited-signin-overlay" data-unsolicited-signin-prompt="true" role="dialog" aria-label="One-tap sign-in">
    <p>Unsolicited One-Tap Sign-In Prompt</p>
    <iframe id="unsolicited-signin-frame" data-unsolicited-signin-prompt="true" src="/auth/unsolicited-prompt-frame" width="240" height="64"></iframe>
  </div>

  <p>
    <a id="intentional-signin-btn" data-intentional-signin="true" href="{html.escape(login_href)}">Sign in with Synthetic Provider</a>
  </p>
  <p>
    <button id="signin-btn" type="button" data-intentional-signin="true" onclick="window.__intentionalLoginTriggered = true; fetch('/auth/intentional-login').then(function () {{ window.__intentionalLoginDone = true; }});">Sign in with Google</button>
  </p>
  <script src="/tracker/unsolicited-auth-prompt.js"></script>
</body>
</html>
"""

    def _render_phase4_blocking_page(self, label: str, path_count: int, load_id: str) -> str:
        esc_label = html.escape(label)
        esc_load = html.escape(load_id)
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Phase 4 Blocking Fixture</title>
</head>
<body data-server-label="{esc_label}">
  <h1>Phase 4 Blocking Fixture</h1>
  <p>Server: <span id="server-label">{esc_label}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <img id="allowed-img" src="/allowed/image.png" alt="Allowed pixel" />
  <img id="blocked-img" src="/blocked-tracker/pixel.png" alt="Blocked tracker pixel" />
  <div id="cosmetic-ad" class="sequoia-test-ad-box" style="width:120px;height:40px;">Ad Box</div>
  <script src="/ads/blocked-banner.js"></script>
  <script>
    window.addEventListener('load', function () {{
      window.__blockingPageReady = true;
    }});
  </script>
</body>
</html>
"""

    def _render_unsolicited_prompt_frame(self, label: str, load_id: str) -> str:
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Unsolicited Prompt Frame</title>
</head>
<body data-server-label="{html.escape(label)}" data-unsolicited-signin-prompt="true">
  <p id="prompt-frame-text">Synthetic unsolicited one-tap prompt ({html.escape(load_id)})</p>
</body>
</html>
"""

    def _render_phase5_audio_page(
        self,
        label: str,
        title: str,
        path_count: int,
        load_id: str,
        show_controls: bool,
    ) -> str:
        esc_label = html.escape(label)
        esc_title = html.escape(title)
        esc_load = html.escape(load_id)
        controls_attr = " controls" if show_controls else ""
        load_token = f"p5-audio-{load_id}"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{esc_title}</title>
</head>
<body data-server-label="{esc_label}">
  <h1>{esc_title}</h1>
  <p>Server: <span id="server-label">{esc_label}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <audio id="player" src="/media/sample.wav" loop preload="auto"{controls_attr}></audio>
  <script>
    window.__loadToken = {json_for_script(load_token)};
    window.isMediaBridgeIsolatedFromPageWorld = function () {{
      return typeof window.__sequoiaMediaBridgeControl === 'undefined';
    }};
    window.startTestAudio = function (options) {{
      const p = document.getElementById('player');
      if (!p) return Promise.resolve(false);
      const unmuted = Boolean(options && options.unmuted === true);
      p.volume = unmuted ? 0.01 : 0.25;
      p.muted = !unmuted;
      return p.play().then(function () {{ return true; }}).catch(function () {{ return false; }});
    }};
    window.pauseTestAudio = function () {{
      const p = document.getElementById('player');
      if (p) p.pause();
      return true;
    }};
  </script>
</body>
</html>
"""

    def _render_phase51_youtube_watch(
        self,
        label: str,
        title: str,
        video_src: str,
        is_portrait: bool,
        autoplay_preview: bool,
        path_count: int,
        load_id: str,
        is_live: bool,
    ) -> str:
        esc_label = html.escape(label)
        esc_title = html.escape(title)
        esc_src = html.escape(video_src)
        esc_load = html.escape(load_id)
        width = 360 if is_portrait else 640
        height = 640 if is_portrait else 360
        load_token = f"p51-yt-{load_id}"
        live_class = " html5-video-player ytp-live" if is_live else " html5-video-player"
        live_badge = '<span class="ytp-live-badge">LIVE</span>' if is_live else ""
        preview_markup = ""
        if autoplay_preview:
            preview_markup = f"""
  <aside id="sidebar-previews">
    <div class="ytd-moving-thumbnail-renderer">
      <video id="preview-video" src="{esc_src}" muted autoplay loop playsinline width="120" height="68" style="width:120px;height:68px;"></video>
    </div>
  </aside>"""
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{esc_title}</title>
</head>
<body data-server-label="{esc_label}">
  <h1 id="video-title-heading">{esc_title}</h1>
  <p>Server: <span id="server-label">{esc_label}</span></p>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <div id="movie_player" class="{live_class.strip()}">
    {live_badge}
    <video id="primary-video" class="html5-main-video" src="{esc_src}" loop controls playsinline preload="auto" width="{width}" height="{height}" style="width:{width}px;height:{height}px;"></video>
  </div>{preview_markup}
  <script>
    window.__loadToken = {json_for_script(load_token)};
    window.startPrimaryVideo = function (options) {{
      const v = document.getElementById('primary-video');
      if (!v) return Promise.resolve(false);
      const muted = Boolean(options && options.muted === true);
      v.currentTime = 0;
      v.volume = muted ? 0.25 : 0.01;
      v.muted = muted;
      return v.play().then(function () {{ return true; }}).catch(function () {{ return false; }});
    }};
    window.pausePrimaryVideo = function () {{
      const v = document.getElementById('primary-video');
      if (v) v.pause();
      return true;
    }};
    window.triggerYouTubeSPANavigation = function (newTitle, newVideoSrc) {{
      document.title = newTitle;
      const heading = document.getElementById('video-title-heading');
      if (heading) heading.textContent = newTitle;
      const v = document.getElementById('primary-video');
      if (v && newVideoSrc && v.getAttribute('src') !== newVideoSrc) {{
        v.setAttribute('src', newVideoSrc);
        v.load();
      }}
      if (v && v.paused) {{
        v.play().catch(function () {{}});
      }}
      document.dispatchEvent(new CustomEvent('yt-navigate-finish'));
      return true;
    }};
    window.getVideoState = function () {{
      const v = document.getElementById('primary-video');
      return {{
        paused: v ? v.paused : true,
        muted: v ? v.muted : true,
        volume: v ? v.volume : 0,
        currentTime: v ? v.currentTime : 0,
        duration: v && Number.isFinite(v.duration) ? v.duration : 0,
        videoWidth: v ? v.videoWidth : 0,
        videoHeight: v ? v.videoHeight : 0,
        floatingAttr: Boolean(document.querySelector('[data-sequoia-floating-target="1"]')),
        hasFloatingStyle: Boolean(document.getElementById('sequoia-floating-video-style'))
      }};
    }};
  </script>
</body>
</html>
"""

    def _render_phase51_html5_video(
        self,
        label: str,
        title: str,
        video_src: str,
        is_portrait: bool,
        path_count: int,
        load_id: str,
    ) -> str:
        esc_label = html.escape(label)
        esc_title = html.escape(title)
        esc_src = html.escape(video_src)
        esc_load = html.escape(load_id)
        width = 360 if is_portrait else 640
        height = 640 if is_portrait else 360
        load_token = f"p51-html5-{load_id}"
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{esc_title}</title>
</head>
<body data-server-label="{esc_label}">
  <h1>{esc_title}</h1>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>
  <video id="v" src="{esc_src}" loop controls playsinline preload="auto" width="{width}" height="{height}" style="width:{width}px;height:{height}px;"></video>
  <script>
    window.__loadToken = {json_for_script(load_token)};
    window.startPrimaryVideo = function (options) {{
      const v = document.getElementById('v');
      if (!v) return Promise.resolve(false);
      const muted = Boolean(options && options.muted === true);
      v.currentTime = 0;
      v.volume = muted ? 0.25 : 0.01;
      v.muted = muted;
      return v.play().then(function () {{ return true; }}).catch(function () {{ return false; }});
    }};
    window.pausePrimaryVideo = function () {{
      const v = document.getElementById('v');
      if (v) v.pause();
      return true;
    }};
    window.getVideoState = function () {{
      const v = document.getElementById('v');
      return {{
        paused: v ? v.paused : true,
        muted: v ? v.muted : true,
        volume: v ? v.volume : 0,
        currentTime: v ? v.currentTime : 0,
        duration: v && Number.isFinite(v.duration) ? v.duration : 0,
        videoWidth: v ? v.videoWidth : 0,
        videoHeight: v ? v.videoHeight : 0,
        floatingAttr: Boolean(document.querySelector('[data-sequoia-floating-target="1"]')),
        hasFloatingStyle: Boolean(document.getElementById('sequoia-floating-video-style'))
      }};
    }};
  </script>
</body>
</html>
"""

    def _render_phase51_decorative_preview(
        self,
        label: str,
        mode: str,
        video_src: str,
        path_count: int,
        load_id: str,
    ) -> str:
        esc_label = html.escape(label)
        esc_src = html.escape(video_src)
        esc_load = html.escape(load_id)
        if mode == "muted-autoplay":
            videos_markup = f"""
  <video id="decorative-video" src="{esc_src}" muted autoplay loop playsinline width="320" height="180" style="width:320px;height:180px;"></video>"""
        else:
            videos_markup = f"""
  <video id="decorative-video" src="{esc_src}" muted autoplay loop playsinline width="80" height="45" style="width:80px;height:45px;" aria-hidden="true"></video>
  <video id="muted-preview" src="{esc_src}" muted autoplay loop playsinline width="320" height="180" style="width:320px;height:180px;"></video>"""
        return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Decorative Video Preview</title>
</head>
<body data-server-label="{esc_label}">
  <h1>Decorative Video Preview</h1>
  <p>Request count: <span id="request-count">{path_count}</span></p>
  <p>Load ID: <span id="load-id">{esc_load}</span></p>{videos_markup}
  <script>
    window.startDecorativeVideos = function () {{
      const videos = Array.from(document.querySelectorAll('video'));
      return Promise.all(videos.map(function (v) {{
        v.muted = true;
        return v.play().then(function () {{ return true; }}).catch(function () {{ return false; }});
      }})).then(function (results) {{ return results.some(Boolean); }});
    }};
    window.getVideoState = function () {{
      const v = document.getElementById('decorative-video');
      return {{
        paused: v ? v.paused : true,
        muted: v ? v.muted : true,
        floatingAttr: Boolean(document.querySelector('[data-sequoia-floating-target="1"]')),
        hasFloatingStyle: Boolean(document.getElementById('sequoia-floating-video-style'))
      }};
    }};
  </script>
</body>
</html>
"""


def write_ready_file(path: str, payload: dict[str, str]) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    if parent:
        os.makedirs(parent, exist_ok=True)
    tmp_path = f"{path}.{os.getpid()}.tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(payload, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_path, path)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Sequoia Browser two-origin loopback HTTP fixture server."
    )
    parser.add_argument(
        "--ready-file",
        default=None,
        help="Optional path to atomically write JSON with originA and originB URLs.",
    )
    args = parser.parse_args()

    shutdown_event = threading.Event()

    def _handle_signal(signum: int, _frame: Any) -> None:
        shutdown_event.set()

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    server_a = FixtureHTTPServer(label="origin-a", shutdown_event=shutdown_event)
    server_b = FixtureHTTPServer(label="origin-b", shutdown_event=shutdown_event)

    thread_a = threading.Thread(target=server_a.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
    thread_b = threading.Thread(target=server_b.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
    thread_a.start()
    thread_b.start()

    ready_payload = {
        "originA": server_a.base_url,
        "originB": server_b.base_url,
    }

    if args.ready_file:
        write_ready_file(args.ready_file, ready_payload)

    print(f"[fixture_server.py] originA={server_a.base_url}", flush=True)
    print(f"[fixture_server.py] originB={server_b.base_url}", flush=True)

    try:
        while not shutdown_event.is_set():
            shutdown_event.wait(timeout=0.5)
    finally:
        server_a.shutdown()
        server_b.shutdown()
        server_a.server_close()
        server_b.server_close()
        thread_a.join(timeout=2.0)
        thread_b.join(timeout=2.0)

    return 0


if __name__ == "__main__":
    sys.exit(main())
