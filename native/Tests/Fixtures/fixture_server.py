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
import os
import signal
import sys
import threading
import time
import urllib.parse
import uuid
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


def sanitize_cookie_value(value: str) -> str:
    return urllib.parse.quote(value, safe="-._~")


class OriginState:
    def __init__(self, label: str) -> None:
        self.label = label
        self._lock = threading.Lock()
        self._requests: dict[str, int] = {}
        self._total_requests: int = 0
        self._post_submissions: int = 0
        self._load_sequence: int = 0

    def record_request(self, method: str, raw_path: str) -> tuple[int, int, str, int]:
        with self._lock:
            self._total_requests += 1
            self._requests[raw_path] = self._requests.get(raw_path, 0) + 1
            self._load_sequence += 1
            if method == "POST" and raw_path == "/form-submit":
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

    def _handle_request(self, method: str) -> None:
        raw_target = self.path
        if "?" in raw_target:
            raw_path, raw_query = raw_target.split("?", 1)
        else:
            raw_path, raw_query = raw_target, ""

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

        doc = (
            "<!doctype html><html lang='en'><head><meta charset='utf-8'>"
            "<title>404 Not Found</title></head>"
            f"<body><h1>404 Not Found</h1><p id='missing-path'>{html.escape(raw_target)}</p></body></html>"
        )
        self._send_html(doc, status=404, head_only=head_only)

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

    # MARK: - HTML Renderers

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
