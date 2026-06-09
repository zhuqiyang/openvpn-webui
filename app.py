#!/usr/bin/env python3
"""
OpenVPN WebUI - Main Entry Point
Pure Python stdlib — no pip dependencies required.
Token-based authentication with login page.
"""

import json
import os
import re
import sys
from http.server import HTTPServer, SimpleHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from openvpn_webui.server import (
    get_server_status, start_server, stop_server, restart_server,
    get_server_logs, get_server_config, get_server_stats,
)
from openvpn_webui.clients import (
    list_clients, create_client, revoke_client, get_ovpn_path,
)
from openvpn_webui.auth import (
    verify_password, create_session, validate_token, revoke_token,
)

HOST = os.environ.get("OVPN_WEBUI_HOST", "127.0.0.1")
PORT = int(os.environ.get("OVPN_WEBUI_PORT", "8080"))
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
STATIC_DIR = os.path.join(BASE_DIR, "static")
TEMPLATES_DIR = os.path.join(BASE_DIR, "templates")
CLIENTS_DIR = os.path.join(BASE_DIR, "clients")

# Public paths that don't require auth
PUBLIC_API = {"/api/login", "/api/auth-check"}
PUBLIC_STATIC = {"/login.html", "/static/login.css"}

MIME_MAP = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".json": "application/json",
    ".png": "image/png",
    ".svg": "image/svg+xml",
    ".ico": "image/x-icon",
    ".woff2": "font/woff2",
}


def _json(handler, data, status=200):
    body = json.dumps(data, ensure_ascii=False, indent=2).encode("utf-8")
    handler.send_response(status)
    handler.send_header("Content-Type", "application/json; charset=utf-8")
    handler.send_header("Content-Length", str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)


def _read_json(handler):
    cl = int(handler.headers.get("Content-Length", 0))
    if cl == 0:
        return {}
    try:
        return json.loads(handler.rfile.read(cl))
    except Exception:
        return {}


def _get_token(handler):
    """Extract Bearer token from Authorization header or query param."""
    auth = handler.headers.get("Authorization", "")
    if auth.startswith("Bearer "):
        return auth[7:]
    # Fallback: check query param (for download links)
    p = urlparse(handler.path)
    q = {k: v[0] for k, v in parse_qs(p.query).items()}
    return q.get("token", "")


def _check_auth(handler):
    """Returns False if auth required and missing/invalid, True otherwise."""
    token = _get_token(handler)
    if not validate_token(token):
        _json(handler, {"error": "Unauthorized", "require_login": True}, 401)
        return False
    return True


def _serve_file(handler, path):
    """Serve a static file, or login.html, or index.html for SPA routes."""
    # HTML pages are public — auth is checked client-side by JS + API routes
    # Handle login page
    if path == "/login.html":
        file_path = os.path.join(TEMPLATES_DIR, "login.html")
        if os.path.isfile(file_path):
            with open(file_path, "rb") as f:
                body = f.read()
            handler.send_response(200)
            handler.send_header("Content-Type", "text/html; charset=utf-8")
            handler.send_header("Content-Length", str(len(body)))
            handler.send_header("Cache-Control", "no-cache")
            handler.end_headers()
            handler.wfile.write(body)
            return

    # Map to actual filesystem path
    if path in ("/", "/index.html", ""):
        file_path = os.path.join(TEMPLATES_DIR, "index.html")
    elif path.startswith("/static/"):
        file_path = os.path.join(STATIC_DIR, path[8:])
    else:
        rel = path.lstrip("/")
        cand = os.path.join(STATIC_DIR, rel)
        if os.path.isfile(cand):
            file_path = cand
        else:
            file_path = os.path.join(TEMPLATES_DIR, "index.html")

    if not os.path.isfile(file_path):
        return _json(handler, {"error": "Not found"}, 404)

    ext = os.path.splitext(file_path)[1].lower()
    mime = MIME_MAP.get(ext, "application/octet-stream")
    try:
        with open(file_path, "rb") as f:
            body = f.read()
        handler.send_response(200)
        handler.send_header("Content-Type", mime)
        handler.send_header("Content-Length", str(len(body)))
        handler.send_header("Cache-Control", "no-cache")
        handler.end_headers()
        handler.wfile.write(body)
    except Exception as e:
        _json(handler, {"error": str(e)}, 500)


class Handler(SimpleHTTPRequestHandler):

    def do_GET(self):
        p = urlparse(self.path)
        path = p.path.rstrip("/") or "/"
        q = {k: v[0] for k, v in parse_qs(p.query).items()}

        # ── Public API routes (no auth required) ──
        if path == "/api/auth-check":
            token = _get_token(self)
            if validate_token(token):
                return _json(self, {"authenticated": True})
            return _json(self, {"authenticated": False}, 401)

        # ── Protected API routes ──
        if path.startswith("/api/"):
            if not _check_auth(self):
                return

        if path == "/api/server/status":
            return _json(self, get_server_status())
        if path == "/api/server/logs":
            return _json(self, get_server_logs(q.get("lines", "50")))
        if path == "/api/server/config":
            return _json(self, get_server_config())
        if path == "/api/server/stats":
            return _json(self, get_server_stats())
        if path == "/api/clients":
            return _json(self, list_clients())

        # Client OVPN download: /api/clients/<name>/download
        m = re.match(r'^/api/clients/([^/]+)/download$', path)
        if m:
            ovpn = get_ovpn_path(m.group(1))
            if ovpn and os.path.exists(ovpn):
                try:
                    with open(ovpn, "rb") as f:
                        content = f.read()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/x-openvpn-profile")
                    self.send_header("Content-Disposition",
                                     f'attachment; filename="{m.group(1)}.ovpn"')
                    self.send_header("Content-Length", str(len(content)))
                    self.end_headers()
                    self.wfile.write(content)
                except Exception as e:
                    _json(self, {"error": str(e)}, 500)
            else:
                _json(self, {"error": "OVPN file not found"}, 404)
            return

        # Static / SPA fallback
        return _serve_file(self, path)

    def do_POST(self):
        p = urlparse(self.path)
        path = p.path.rstrip("/") or "/"
        body = _read_json(self)

        # ── Public: login ──
        if path == "/api/login":
            password = body.get("password", "")
            if verify_password(password):
                token = create_session()
                return _json(self, {"success": True, "token": token})
            return _json(self, {"success": False, "message": "密码错误"}, 401)

        # ── Public: logout ──
        if path == "/api/logout":
            token = _get_token(self)
            if token:
                revoke_token(token)
            return _json(self, {"success": True})

        # ── Protected routes ──
        if not _check_auth(self):
            return

        if path == "/api/server/start":
            return _json(self, start_server())
        if path == "/api/server/stop":
            return _json(self, stop_server())
        if path == "/api/server/restart":
            return _json(self, restart_server())
        if path == "/api/clients":
            name = body.get("name", "").strip()
            if not name:
                return _json(self, {"error": "Client name is required"}, 400)
            return _json(self, create_client(name))

        return _json(self, {"error": "Not found"}, 404)

    def do_DELETE(self):
        p = urlparse(self.path)
        path = p.path.rstrip("/") or "/"

        if not _check_auth(self):
            return

        m = re.match(r'^/api/clients/([^/]+)$', path)
        if m:
            return _json(self, revoke_client(m.group(1)))

        return _json(self, {"error": "Not found"}, 404)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
        self.end_headers()

    def log_message(self, fmt, *args):
        print(f"[webui] {args[0]}")


def main():
    os.makedirs(STATIC_DIR, exist_ok=True)
    os.makedirs(CLIENTS_DIR, exist_ok=True)

    srv = HTTPServer((HOST, PORT), Handler)
    print(f"\n{'='*50}")
    print(f"  OpenVPN WebUI")
    print(f"  http://{HOST}:{PORT}")
    print(f"{'='*50}\n")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down.")
        srv.shutdown()


if __name__ == "__main__":
    main()
