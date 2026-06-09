#!/bin/bash
set -e

# ============================================================
#  OpenVPN WebUI — One-Click Install Script
#  Deploy on any Ubuntu/Debian machine with Python 3.
#
#  Usage:
#    chmod +x install.sh
#    sudo ./install.sh
#
#  Configurable via env vars:
#    WEBUI_PASSWORD  — admin password (default: admin)
#    WEBUI_PORT      — listen port (default: 8080)
#    WEBUI_HOST      — bind address (default: 127.0.0.1)
#    CA_PASSPHRASE   — CA private key password
#    PKI_DIR         — EasyRSA PKI directory (default: /root/openvpn-ca)
# ============================================================

INSTALL_DIR="${INSTALL_DIR:-/opt/openvpn-webui}"
WEBUI_PASSWORD="${WEBUI_PASSWORD:-admin}"
WEBUI_PORT="${WEBUI_PORT:-8080}"
WEBUI_HOST="${WEBUI_HOST:-127.0.0.1}"
CA_PASSPHRASE="${CA_PASSPHRASE:-}"
PKI_DIR="${PKI_DIR:-/root/openvpn-ca}"
OVPN_SERVER_DIR="${OVPN_SERVER_DIR:-/etc/openvpn/server}"

echo "========================================"
echo " OpenVPN WebUI Installer"
echo "========================================"
echo " Install dir: $INSTALL_DIR"
echo " WebUI port:  $WEBUI_PORT"
echo " WebUI host:  $WEBUI_HOST"
echo " PKI dir:     $PKI_DIR"
echo ""

# ── System dependencies ──
echo "[1/5] Checking dependencies..."
if ! python3 --version &>/dev/null; then
    echo "  -> Installing python3..."
    apt-get update -qq && apt-get install -y -qq python3
fi
echo "  -> python3: $(python3 --version)"

if ! systemctl is-active openvpn-server@server &>/dev/null; then
    echo "  -> WARNING: OpenVPN server not running. WebUI can manage it once configured."
fi

# ── Create directory structure ──
echo "[2/5] Creating directory structure..."
mkdir -p "$INSTALL_DIR"/{openvpn_webui,templates,static,clients}
mkdir -p /etc/systemd/system

# ── Write source files ──
echo "[3/5] Writing application files..."

# --- openvpn_webui/__init__.py ---
cat > "$INSTALL_DIR/openvpn_webui/__init__.py" << 'PYEOF'

PYEOF

# --- openvpn_webui/auth.py ---
cat > "$INSTALL_DIR/openvpn_webui/auth.py" << 'PYEOF'
import os
import secrets
import time

ADMIN_PASSWORD = os.environ.get("WEBUI_PASSWORD", "admin")
TOKEN_TTL = int(os.environ.get("WEBUI_TOKEN_TTL", "86400"))

_tokens = {}

def generate_token():
    return secrets.token_hex(32)

def verify_password(password):
    return secrets.compare_digest(password, ADMIN_PASSWORD)

def create_session():
    token = generate_token()
    _tokens[token] = time.time() + TOKEN_TTL
    _cleanup()
    return token

def validate_token(token):
    if not token:
        return False
    expiry = _tokens.get(token)
    if expiry is None:
        return False
    if time.time() > expiry:
        del _tokens[token]
        return False
    return True

def revoke_token(token):
    _tokens.pop(token, None)

def _cleanup():
    now = time.time()
    expired = [t for t, e in _tokens.items() if now > e]
    for t in expired:
        del _tokens[t]
PYEOF

# --- openvpn_webui/server.py ---
cat > "$INSTALL_DIR/openvpn_webui/server.py" << PYEOF
import subprocess
import re
import os
from datetime import datetime

SERVICE_NAME = "openvpn-server@server"
STATUS_LOG = os.environ.get("OVPN_STATUS_LOG", "/etc/openvpn/server/openvpn-status.log")
IPP_FILE = os.environ.get("OVPN_IPP_FILE", "/etc/openvpn/server/ipp.txt")
SERVER_CONF = os.environ.get("OVPN_SERVER_CONF", "/etc/openvpn/server/server.conf")

def run_cmd(cmd, timeout=30):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout.strip(), r.stderr.strip()
    except subprocess.TimeoutExpired:
        return -1, "", "Command timed out"
    except Exception as e:
        return -1, "", str(e)

def get_server_status():
    code, stdout, _ = run_cmd(f"systemctl is-active {SERVICE_NAME}")
    running = (code == 0 and stdout == "active")
    clients = parse_status_log() if running else []
    uptime = get_server_uptime() if running else ""
    return {"running": running, "uptime": uptime, "connected_clients": clients, "total_connected": len(clients)}

def parse_status_log():
    if not os.path.exists(STATUS_LOG):
        return []
    clients = []
    try:
        with open(STATUS_LOG) as f:
            content = f.read()
        in_section = False
        for line in content.split("\n"):
            line = line.strip()
            if line.startswith("HEADER,CLIENT_LIST"):
                in_section = True; continue
            if line.startswith("HEADER,ROUTING_TABLE"):
                in_section = False; continue
            if not in_section or not line.startswith("CLIENT_LIST,"):
                continue
            parts = line.split(",")
            if len(parts) >= 9:
                clients.append({
                    "name": parts[1], "real_ip": parts[2], "virtual_ip": parts[3],
                    "bytes_in": int(parts[5]) if parts[5].isdigit() else 0,
                    "bytes_out": int(parts[6]) if parts[6].isdigit() else 0,
                    "connected_since": parts[7],
                })
    except Exception:
        pass
    return clients

def get_server_uptime():
    code, stdout, _ = run_cmd(f"systemctl show {SERVICE_NAME} --property=ActiveEnterTimestamp")
    if code != 0 or not stdout:
        return ""
    m = re.search(r"=\w+\s+([\d\-]+)\s+([\d:]+)", stdout)
    if not m:
        return ""
    try:
        start = datetime.strptime(f"{m.group(1)} {m.group(2)}", "%Y-%m-%d %H:%M:%S")
        delta = datetime.now() - start
        h, rem = divmod(int(delta.total_seconds()), 3600)
        return f"{h}h {rem // 60}m" if h > 0 else f"{rem // 60}m"
    except Exception:
        return ""

def start_server():
    code, _, stderr = run_cmd(f"systemctl start {SERVICE_NAME}")
    return {"success": code == 0, "message": "Started" if code == 0 else (stderr or "Failed")}

def stop_server():
    code, _, stderr = run_cmd(f"systemctl stop {SERVICE_NAME}")
    return {"success": code == 0, "message": "Stopped" if code == 0 else (stderr or "Failed")}

def restart_server():
    code, _, stderr = run_cmd(f"systemctl restart {SERVICE_NAME}")
    return {"success": code == 0, "message": "Restarted" if code == 0 else (stderr or "Failed")}

def get_server_logs(lines="50"):
    lines = str(min(max(int(lines), 1), 500))
    code, stdout, _ = run_cmd(f"journalctl -u {SERVICE_NAME} --no-pager -n {lines} -o short-iso")
    return {"logs": stdout.split("\n") if stdout else []}

def get_server_config():
    if not os.path.exists(SERVER_CONF):
        return {"config": "", "error": "Config file not found"}
    try:
        with open(SERVER_CONF) as f:
            return {"config": f.read()}
    except Exception as e:
        return {"config": "", "error": str(e)}

def get_server_stats():
    stats = {}
    if os.path.exists(STATUS_LOG):
        try:
            with open(STATUS_LOG) as f:
                for line in f:
                    line = line.strip()
                    if line.startswith("GLOBAL_STATS,"):
                        parts = line.split(",")
                        if len(parts) >= 3:
                            stats[parts[1]] = parts[2]
        except Exception:
            pass
    ipp = {}
    if os.path.exists(IPP_FILE):
        try:
            with open(IPP_FILE) as f:
                for line in f:
                    line = line.strip()
                    if "," in line:
                        n, ip = line.split(",", 1)
                        ipp[n] = ip.rstrip(",")
        except Exception:
            pass
    return {"global_stats": stats, "ipp_assignments": ipp}
PYEOF

# --- openvpn_webui/clients.py ---
cat > "$INSTALL_DIR/openvpn_webui/clients.py" << PYEOF
import os, re, subprocess

PKI_DIR = os.environ.get("PKI_DIR", "/root/openvpn-ca")
CLIENTS_DIR = os.path.join(os.environ.get("INSTALL_DIR", "/opt/openvpn-webui"), "clients")
TA_KEY = os.environ.get("OVPN_TA_KEY", "/etc/openvpn/server/ta.key")
SERVER_IP_FILE = os.path.join(os.environ.get("INSTALL_DIR", "/opt/openvpn-webui"), "server_ip.txt")
CA_PASSPHRASE = os.environ.get("CA_PASSPHRASE", "")

def _easyrsa_env():
    env = os.environ.copy()
    env["EASYRSA_BATCH"] = "1"
    if CA_PASSPHRASE:
        env["EASYRSA_PASSIN"] = f"pass:{CA_PASSPHRASE}"
    return env

def run_cmd(cmd, cwd=None, timeout=60, env=None):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout, cwd=cwd, env=env)
        return r.returncode, r.stdout.strip(), r.stderr.strip()
    except subprocess.TimeoutExpired:
        return -1, "", "Command timed out"
    except Exception as e:
        return -1, "", str(e)

def _validate_name(name):
    return bool(name) and len(name) <= 32 and bool(re.match(r'^[a-zA-Z0-9][a-zA-Z0-9\-_]*$', name))

def _get_server_ip():
    if os.path.exists(SERVER_IP_FILE):
        with open(SERVER_IP_FILE) as f:
            return f.read().strip() or "127.0.0.1"
    code, stdout, _ = run_cmd("ip -4 addr show scope global | grep inet | head -1")
    if code == 0:
        m = re.search(r'inet\s+([\d.]+)', stdout)
        if m:
            ip = m.group(1)
            with open(SERVER_IP_FILE, "w") as f:
                f.write(ip)
            return ip
    return "127.0.0.1"

def list_clients():
    clients = {}
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    if os.path.exists(index_file):
        try:
            with open(index_file) as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    parts = line.split("\t")
                    if len(parts) < 5:
                        continue
                    flag = parts[0].strip()
                    cn_match = None
                    for p in parts[3:]:
                        cn_match = re.search(r'/CN=([^/]+)', p)
                        if cn_match:
                            break
                    if not cn_match:
                        continue
                    name = cn_match.group(1)
                    cert_status = "revoked" if flag.startswith("R") else ("expired" if flag.startswith("E") else "active")
                    serial = ""
                    for p in parts:
                        ps = p.strip()
                        if len(ps) >= 30 and all(c in '0123456789ABCDEFabcdef' for c in ps):
                            serial = ps
                            break
                    clients[name] = {"name": name, "cert_status": cert_status, "serial": serial, "expires": parts[1].strip() if len(parts) > 1 else ""}
        except Exception:
            pass

    online = {}
    status_log = os.environ.get("OVPN_STATUS_LOG", "/etc/openvpn/server/openvpn-status.log")
    if os.path.exists(status_log):
        try:
            with open(status_log) as f:
                content = f.read()
            in_section = False
            for line in content.split("\n"):
                line = line.strip()
                if line.startswith("HEADER,CLIENT_LIST"):
                    in_section = True; continue
                if line.startswith("HEADER,ROUTING_TABLE"):
                    in_section = False; continue
                if not in_section or not line.startswith("CLIENT_LIST,"):
                    continue
                parts = line.split(",")
                if len(parts) >= 9:
                    online[parts[1]] = {"virtual_ip": parts[3], "real_ip": parts[2],
                        "bytes_in": int(parts[5]) if parts[5].isdigit() else 0,
                        "bytes_out": int(parts[6]) if parts[6].isdigit() else 0,
                        "connected_since": parts[7]}
        except Exception:
            pass

    ipp = {}
    ipp_file = "/etc/openvpn/server/ipp.txt"
    if os.path.exists(ipp_file):
        try:
            with open(ipp_file) as f:
                for line in f:
                    if "," in line:
                        n, ip = line.strip().split(",", 1)
                        ipp[n] = ip.rstrip(",")
        except Exception:
            pass

    result = []
    for name, info in clients.items():
        entry = dict(info)
        entry["has_ovpn"] = os.path.exists(os.path.join(CLIENTS_DIR, f"{name}.ovpn"))
        if name in online:
            entry["status"] = "online"
            entry["virtual_ip"] = online[name]["virtual_ip"]
            entry["traffic"] = {"bytes_in": online[name]["bytes_in"], "bytes_out": online[name]["bytes_out"]}
            entry["connected_since"] = online[name]["connected_since"]
        else:
            entry["status"] = entry["cert_status"]
            entry["virtual_ip"] = ipp.get(name, "")
            entry["traffic"] = {"bytes_in": 0, "bytes_out": 0}
            entry["connected_since"] = ""
        result.append(entry)
    result.sort(key=lambda x: (0 if x["status"] == "online" else 1, x["name"]))
    return {"clients": result}

def create_client(name):
    if not _validate_name(name):
        return {"success": False, "message": "Invalid client name. Use a-z, 0-9, -, _ (max 32)."}
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    if os.path.exists(index_file):
        try:
            with open(index_file) as f:
                if f"/CN={name}" in f.read():
                    return {"success": False, "message": f"Client '{name}' already exists."}
        except Exception:
            pass
    code, stdout, stderr = run_cmd(f"./easyrsa build-client-full {name} nopass", cwd=PKI_DIR, timeout=300, env=_easyrsa_env())
    combined = f"{stdout}\n{stderr}"
    cert_path = os.path.join(PKI_DIR, "pki", "issued", f"{name}.crt")
    key_path = os.path.join(PKI_DIR, "pki", "private", f"{name}.key")
    if not (os.path.exists(cert_path) and os.path.exists(key_path)):
        real_errors = [l.strip() for l in combined.split("\n") if l.strip() and not all(c in '.+* ' for c in l.strip()) and "-----" not in l]
        err = "; ".join(real_errors[-5:]) if real_errors else "Unknown error"
        return {"success": False, "message": f"Certificate creation failed: {err}"}
    try:
        ovpn = _generate_ovpn(name)
        os.makedirs(CLIENTS_DIR, exist_ok=True)
        with open(os.path.join(CLIENTS_DIR, f"{name}.ovpn"), "w") as f:
            f.write(ovpn)
    except Exception as e:
        return {"success": False, "message": f"OVPN file generation failed: {e}"}
    return {"success": True, "message": f"Client '{name}' created.", "name": name}

def revoke_client(name):
    if not _validate_name(name):
        return {"success": False, "message": "Invalid client name."}
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    exists = is_revoked = False
    if os.path.exists(index_file):
        try:
            with open(index_file) as f:
                for line in f:
                    if f"/CN={name}" in line:
                        exists = True
                        if line.strip().startswith("R"):
                            is_revoked = True
                        break
        except Exception:
            pass
    if not exists:
        return {"success": False, "message": f"Client '{name}' not found."}
    if is_revoked:
        return {"success": False, "message": f"Client '{name}' is already revoked."}
    code, stdout, stderr = run_cmd(f"./easyrsa revoke {name}", cwd=PKI_DIR, timeout=120, env=_easyrsa_env())
    if code != 0:
        return {"success": False, "message": f"Revocation failed: {stderr or stdout}"}
    run_cmd("./easyrsa gen-crl", cwd=PKI_DIR, timeout=120, env=_easyrsa_env())
    run_cmd("cp /root/openvpn-ca/pki/crl.pem /etc/openvpn/server/")
    ovpn_path = os.path.join(CLIENTS_DIR, f"{name}.ovpn")
    if os.path.exists(ovpn_path):
        os.remove(ovpn_path)
    return {"success": True, "message": f"Client '{name}' revoked.", "name": name}

def _generate_ovpn(name):
    def read(path):
        with open(path) as f:
            return f.read()
    ca = read(os.path.join(PKI_DIR, "pki", "ca.crt"))
    cert = read(os.path.join(PKI_DIR, "pki", "issued", f"{name}.crt"))
    key = read(os.path.join(PKI_DIR, "pki", "private", f"{name}.key"))
    ta = read(TA_KEY)
    ip = _get_server_ip()
    def extract(content, tag):
        m = re.search(rf'(-----BEGIN {tag}-----.*?-----END {tag}-----)', content, re.DOTALL)
        return m.group(1) if m else content
    return f"""client
dev tun
proto udp
remote {ip} 1194
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-256-CBC
auth SHA256
verb 3
<ca>
{extract(ca, 'CERTIFICATE')}
</ca>
<cert>
{extract(cert, 'CERTIFICATE')}
</cert>
<key>
{extract(key, 'PRIVATE KEY')}
</key>
<tls-auth>
{extract(ta, 'OpenVPN Static key V1')}
</tls-auth>
key-direction 1
"""

def get_ovpn_path(name):
    p = os.path.join(CLIENTS_DIR, f"{name}.ovpn")
    return p if os.path.exists(p) else None
PYEOF

# --- app.py ---
cat > "$INSTALL_DIR/app.py" << 'PYEOF'
#!/usr/bin/env python3
import json, os, re, sys
from http.server import HTTPServer, SimpleHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from openvpn_webui.server import *
from openvpn_webui.clients import *
from openvpn_webui.auth import *

HOST = os.environ.get("OVPN_WEBUI_HOST", "127.0.0.1")
PORT = int(os.environ.get("OVPN_WEBUI_PORT", "8080"))
BASE = os.path.dirname(os.path.abspath(__file__))
STATIC = os.path.join(BASE, "static")
TMPL = os.path.join(BASE, "templates")
CLIENTS = os.path.join(BASE, "clients")

MIME = {".html":"text/html; charset=utf-8",".css":"text/css; charset=utf-8",".js":"application/javascript; charset=utf-8",".json":"application/json",".png":"image/png",".svg":"image/svg+xml"}

def _json(h, d, s=200):
    b = json.dumps(d, ensure_ascii=False, indent=2).encode()
    h.send_response(s); h.send_header("Content-Type","application/json; charset=utf-8"); h.send_header("Content-Length",str(len(b))); h.end_headers(); h.wfile.write(b)

def _body(h):
    cl = int(h.headers.get("Content-Length",0))
    if cl==0: return {}
    try: return json.loads(h.rfile.read(cl))
    except: return {}

def _token(h):
    a = h.headers.get("Authorization","")
    if a.startswith("Bearer "): return a[7:]
    q = {k:v[0] for k,v in parse_qs(urlparse(h.path).query).items()}
    return q.get("token","")

def _auth(h):
    if not validate_token(_token(h)):
        _json(h, {"error":"Unauthorized","require_login":True}, 401)
        return False
    return True

def _file(h, path):
    if path=="/login.html":
        fp = os.path.join(TMPL,"login.html")
        if os.path.isfile(fp):
            with open(fp,"rb") as f: b=f.read()
            h.send_response(200); h.send_header("Content-Type","text/html; charset=utf-8"); h.send_header("Content-Length",str(len(b))); h.end_headers(); h.wfile.write(b)
            return
    if path in ("/","/index.html",""): fp = os.path.join(TMPL,"index.html")
    elif path.startswith("/static/"): fp = os.path.join(STATIC,path[8:])
    else:
        r = path.lstrip("/"); c = os.path.join(STATIC,r)
        fp = c if os.path.isfile(c) else os.path.join(TMPL,"index.html")
    if not os.path.isfile(fp): return _json(h,{"error":"Not found"},404)
    ext = os.path.splitext(fp)[1].lower()
    with open(fp,"rb") as f: b=f.read()
    h.send_response(200); h.send_header("Content-Type",MIME.get(ext,"application/octet-stream")); h.send_header("Content-Length",str(len(b))); h.send_header("Cache-Control","no-cache"); h.end_headers(); h.wfile.write(b)

class H(SimpleHTTPRequestHandler):
    def do_GET(self):
        p = urlparse(self.path); path = p.path.rstrip("/") or "/"
        q = {k:v[0] for k,v in parse_qs(p.query).items()}
        if path=="/api/auth-check":
            return _json(self,{"authenticated":True}) if validate_token(_token(self)) else _json(self,{"authenticated":False},401)
        if path.startswith("/api/") and not _auth(self): return
        if path=="/api/server/status": return _json(self,get_server_status())
        if path=="/api/server/logs": return _json(self,get_server_logs(q.get("lines","50")))
        if path=="/api/server/config": return _json(self,get_server_config())
        if path=="/api/server/stats": return _json(self,get_server_stats())
        if path=="/api/clients": return _json(self,list_clients())
        m = re.match(r'^/api/clients/([^/]+)/download$',path)
        if m:
            ov = get_ovpn_path(m.group(1))
            if ov and os.path.exists(ov):
                with open(ov,"rb") as f: c=f.read()
                self.send_response(200); self.send_header("Content-Type","application/x-openvpn-profile")
                self.send_header("Content-Disposition",f'attachment; filename="{m.group(1)}.ovpn"')
                self.send_header("Content-Length",str(len(c))); self.end_headers(); self.wfile.write(c)
            else: _json(self,{"error":"OVPN file not found"},404)
            return
        return _file(self,path)

    def do_POST(self):
        p = urlparse(self.path); path = p.path.rstrip("/") or "/"; body = _body(self)
        if path=="/api/login":
            if verify_password(body.get("password","")): return _json(self,{"success":True,"token":create_session()})
            return _json(self,{"success":False,"message":"Wrong password"},401)
        if path=="/api/logout":
            revoke_token(_token(self)); return _json(self,{"success":True})
        if not _auth(self): return
        if path=="/api/server/start": return _json(self,start_server())
        if path=="/api/server/stop": return _json(self,stop_server())
        if path=="/api/server/restart": return _json(self,restart_server())
        if path=="/api/clients":
            n = body.get("name","").strip()
            if not n: return _json(self,{"error":"Client name is required"},400)
            return _json(self,create_client(n))
        return _json(self,{"error":"Not found"},404)

    def do_DELETE(self):
        path = urlparse(self.path).path.rstrip("/") or "/"
        if not _auth(self): return
        m = re.match(r'^/api/clients/([^/]+)$',path)
        if m: return _json(self,revoke_client(m.group(1)))
        return _json(self,{"error":"Not found"},404)

    def do_OPTIONS(self):
        self.send_response(204); self.send_header("Access-Control-Allow-Origin","*")
        self.send_header("Access-Control-Allow-Methods","GET,POST,DELETE,OPTIONS")
        self.send_header("Access-Control-Allow-Headers","Content-Type,Authorization"); self.end_headers()

    def log_message(self,f,*a): print(f"[webui] {a[0]}")

def main():
    os.makedirs(STATIC,exist_ok=True); os.makedirs(CLIENTS,exist_ok=True)
    srv = HTTPServer((HOST,PORT),H)
    print(f"\n  OpenVPN WebUI  http://{HOST}:{PORT}\n")
    try: srv.serve_forever()
    except KeyboardInterrupt: print("\nShutdown."); srv.shutdown()

if __name__=="__main__": main()
PYEOF

# Write frontend files (separate step for readability)
python3 - "$INSTALL_DIR" << 'PYINSTALLER'
import sys, os
d = sys.argv[1]

# login.html
with open(os.path.join(d, "templates", "login.html"), "w") as f:
    f.write(r'''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1.0"><title>OpenVPN WebUI - Login</title>
<script src="https://cdn.tailwindcss.com"></script>
<script src="https://unpkg.com/vue@3/dist/vue.global.prod.js"></script>
<style>body{background:linear-gradient(135deg,#0f172a 0%,#1e293b 100%);min-height:100vh;}</style></head>
<body class="flex items-center justify-center">
<div id="app"><div class="bg-white rounded-2xl shadow-2xl p-8 w-96">
<div class="text-center mb-6"><div class="inline-flex items-center justify-center w-16 h-16 bg-blue-100 rounded-full mb-4"><svg class="w-8 h-8 text-blue-600" fill="none" stroke="currentColor" viewBox="0 0 24 24"><path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M9 12l2 2 4-4m5.618-4.016A11.955 11.955 0 0112 2.944a11.955 11.955 0 01-8.618 3.04A12.02 12.02 0 003 9c0 5.591 3.824 10.29 9 11.622 5.176-1.332 9-6.03 9-11.622 0-1.042-.133-2.052-.382-3.016z"/></svg></div>
<h1 class="text-xl font-bold text-gray-900">OpenVPN WebUI</h1><p class="text-sm text-gray-500 mt-1">Enter admin password</p></div>
<div v-if="error" class="bg-red-50 text-red-600 text-sm rounded-lg px-4 py-2 mb-4">{{ error }}</div>
<input v-model="password" @keyup.enter="login" type="password" placeholder="Password" class="w-full px-4 py-3 border border-gray-300 rounded-lg text-sm focus:outline-none focus:ring-2 focus:ring-blue-400 mb-4">
<button @click="login" :disabled="loading||!password" class="w-full py-3 bg-blue-600 text-white font-medium rounded-lg hover:bg-blue-700 disabled:opacity-50 transition-colors">{{ loading?'Verifying...':'Login' }}</button>
</div></div>
<script>const{createApp,ref}=Vue;createApp({setup(){const p=ref(""),l=ref(false),e=ref("");async function login(){if(!p.value)return;l.value=true;e.value="";try{const r=await fetch("/api/login",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({password:p.value})});const d=await r.json();if(d.success&&d.token){localStorage.setItem("ovpn_token",d.token);window.location.href="/"}else{e.value=d.message||"Login failed"}}catch(x){e.value="Network error"}finally{l.value=false}}return{password:p,loading:l,error:e,login}}}).mount("#app")</script></body></html>''')

# index.html
with open(os.path.join(d, "templates", "index.html"), "w") as f:
    f.write(r'''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1.0"><title>OpenVPN WebUI</title>
<script src="https://unpkg.com/vue@3/dist/vue.global.prod.js"></script>
<script src="https://cdn.tailwindcss.com"></script>
<script src="https://unpkg.com/lucide@latest/dist/umd/lucide.js"></script>
<style>[v-cloak]{display:none}.tab-active{border-bottom:2px solid #3b82f6;color:#2563eb}.btn{padding:8px 16px;border-radius:8px;font-weight:500;transition:all 150ms;font-size:14px;cursor:pointer}.btn:disabled{opacity:.5;cursor:not-allowed}.btn-blue{background:#2563eb;color:#fff}.btn-blue:hover:not(:disabled){background:#1d4ed8}.btn-red{background:#dc2626;color:#fff}.btn-red:hover:not(:disabled){background:#b91c1c}.btn-green{background:#16a34a;color:#fff}.btn-green:hover:not(:disabled){background:#15803d}.btn-gray{background:#e5e7eb;color:#374151}.btn-gray:hover:not(:disabled){background:#d1d5db}.card{background:#fff;border-radius:12px;box-shadow:0 1px 2px rgba(0,0,0,.05);border:1px solid #e5e7eb;padding:24px}.badge{display:inline-flex;align-items:center;padding:2px 10px;border-radius:9999px;font-size:12px;font-weight:500}.badge-green{background:#dcfce7;color:#166534}.badge-red{background:#fee2e2;color:#991b1b}.badge-gray{background:#f3f4f6;color:#4b5563}</style></head>
<body class="bg-gray-50 min-h-screen"><div id="app" v-cloak>
<header class="bg-white border-b border-gray-200 shadow-sm"><div class="max-w-6xl mx-auto px-4 py-4 flex items-center justify-between"><div class="flex items-center gap-3"><i data-lucide="shield" class="w-7 h-7 text-blue-600"></i><div><h1 class="text-xl font-bold text-gray-900">OpenVPN WebUI</h1><p class="text-xs text-gray-500">VPN Server Manager</p></div></div><div class="flex items-center gap-3"><span :class="['badge',serverRunning?'badge-green':'badge-red']"><span class="w-2 h-2 rounded-full mr-1.5" :class="serverRunning?'bg-green-500 animate-pulse':'bg-red-400'"></span>{{ serverRunning?'Running':'Stopped' }}</span><button @click="logout" class="btn btn-gray text-xs py-1.5">Logout</button></div></div></header>
<nav class="bg-white border-b border-gray-200"><div class="max-w-6xl mx-auto px-4 flex gap-0"><button v-for="t in tabs" :key="t.id" @click="activeTab=t.id" :class="['px-5 py-3 text-sm font-medium transition-colors',activeTab===t.id?'tab-active':'text-gray-500 hover:text-gray-700']"><i :data-lucide="t.icon" class="w-4 h-4 inline mr-1.5"></i>{{ t.label }}</button></div></nav>
<main class="max-w-6xl mx-auto px-4 py-6"><div v-if="pageLoading" class="flex items-center justify-center py-20"><div class="text-center"><div class="animate-spin w-10 h-10 border-4 border-blue-200 border-t-blue-600 rounded-full mx-auto mb-3"></div><p class="text-gray-500 text-sm">Loading...</p></div></div><div v-if="!pageLoading">
<div v-if="activeTab==='dashboard'"><div class="grid grid-cols-2 lg:grid-cols-4 gap-4 mb-6"><div class="card"><div class="flex items-center gap-3"><i data-lucide="users" class="w-5 h-5 text-blue-500"></i><span class="text-sm text-gray-500">Online</span></div><p class="text-2xl font-bold mt-2">{{ statusData.total_connected||0 }}</p></div><div class="card"><div class="flex items-center gap-3"><i data-lucide="clock" class="w-5 h-5 text-green-500"></i><span class="text-sm text-gray-500">Uptime</span></div><p class="text-2xl font-bold mt-2">{{ statusData.uptime||'--' }}</p></div><div class="card"><div class="flex items-center gap-3"><i data-lucide="hard-drive" class="w-5 h-5 text-purple-500"></i><span class="text-sm text-gray-500">Traffic IN</span></div><p class="text-2xl font-bold mt-2">{{ formatBytes(totalBytesIn) }}</p></div><div class="card"><div class="flex items-center gap-3"><i data-lucide="upload" class="w-5 h-5 text-orange-500"></i><span class="text-sm text-gray-500">Traffic OUT</span></div><p class="text-2xl font-bold mt-2">{{ formatBytes(totalBytesOut) }}</p></div></div>
<div class="card mb-6"><h2 class="text-lg font-semibold mb-3">Server Control</h2><div class="flex gap-3"><button v-if="!serverRunning" @click="serverAction('start')" :disabled="loading" class="btn btn-green">Start</button><button v-if="serverRunning" @click="serverAction('stop')" :disabled="loading" class="btn btn-red">Stop</button><button v-if="serverRunning" @click="serverAction('restart')" :disabled="loading" class="btn btn-blue">Restart</button><span v-if="loading" class="text-sm text-gray-400 self-center">Working...</span></div></div>
<div class="card"><h2 class="text-lg font-semibold mb-3">Connected Clients</h2><table class="w-full text-sm" v-if="connectedClients.length"><thead><tr class="text-left text-gray-500 border-b"><th class="pb-2">Name</th><th class="pb-2">Virtual IP</th><th class="pb-2">Real IP</th><th class="pb-2">IN</th><th class="pb-2">OUT</th><th class="pb-2">Connected</th></tr></thead><tbody><tr v-for="c in connectedClients" :key="c.name" class="border-b last:border-0"><td class="py-2 font-medium">{{ c.name }}</td><td class="py-2 font-mono text-blue-600">{{ c.virtual_ip }}</td><td class="py-2 font-mono text-gray-500">{{ c.real_ip }}</td><td class="py-2">{{ formatBytes(c.bytes_in) }}</td><td class="py-2">{{ formatBytes(c.bytes_out) }}</td><td class="py-2 text-gray-500">{{ c.connected_since }}</td></tr></tbody></table><p v-else class="text-gray-400 text-sm">No clients connected</p></div></div>
<div v-if="activeTab==='clients'"><div class="flex items-center justify-between mb-4"><h2 class="text-lg font-semibold">Clients ({{ clients.length }})</h2><div class="flex gap-2"><input v-model="newClientName" @keyup.enter="createClient" placeholder="Client name" class="px-3 py-2 border rounded-lg text-sm w-48 focus:outline-none focus:ring-2 focus:ring-blue-300"><button @click="createClient" :disabled="loading" class="btn btn-blue">+ Create</button></div></div><div v-if="msg" :class="['text-sm mb-3 px-3 py-2 rounded',msgType==='ok'?'bg-green-50 text-green-700':'bg-red-50 text-red-700']">{{ msg }}</div><div class="card overflow-x-auto"><table class="w-full text-sm"><thead><tr class="text-left text-gray-500 border-b"><th class="pb-2">Name</th><th class="pb-2">Status</th><th class="pb-2">Virtual IP</th><th class="pb-2">Cert</th><th class="pb-2">Actions</th></tr></thead><tbody><tr v-if="clients.length===0"><td colspan="5" class="py-6 text-center text-gray-400">No clients</td></tr><tr v-for="c in clients" :key="c.name" class="border-b last:border-0"><td class="py-2 font-medium">{{ c.name }}</td><td class="py-2"><span :class="['badge',c.status==='online'?'badge-green':(c.status==='revoked'?'badge-red':'badge-gray')]">{{ c.status==='online'?'Online':(c.status==='revoked'?'Revoked':'Offline') }}</span></td><td class="py-2 font-mono text-sm">{{ c.virtual_ip||'--' }}</td><td class="py-2 text-xs text-gray-500">{{ c.cert_status||'--' }}</td><td class="py-2"><div class="flex gap-2"><button v-if="c.has_ovpn" @click="downloadClient(c.name)" class="btn btn-gray text-xs py-1">Download</button><button v-if="c.status!=='revoked'" @click="revokeClient(c.name)" class="btn btn-red text-xs py-1">Revoke</button></div></td></tr></tbody></table></div></div>
<div v-if="activeTab==='logs'"><div class="flex items-center justify-between mb-4"><h2 class="text-lg font-semibold">Server Logs</h2><button @click="fetchLogs" :disabled="loading" class="btn btn-gray text-sm">Refresh</button></div><div class="card"><pre class="text-xs font-mono text-gray-700 max-h-96 overflow-y-auto whitespace-pre-wrap">{{ logs.join('\n')||'No logs' }}</pre></div></div>
<div v-if="activeTab==='config'"><h2 class="text-lg font-semibold mb-4">Server Config</h2><div class="card"><pre class="text-sm font-mono text-gray-700 whitespace-pre-wrap">{{ configText||'Loading...' }}</pre></div></div>
</div></main></div><script src="/static/app.js"></script></body></html>''')

# app.js
with open(os.path.join(d, "static", "app.js"), "w") as f:
    f.write(r'''const{createApp,ref,computed,onMounted,nextTick,watch}=Vue;
function getToken(){return localStorage.getItem("ovpn_token")||""}
async function api(path,opts={}){const h={"Content-Type":"application/json",Authorization:`Bearer ${getToken()}`,...opts.headers};const r=await fetch(path,{...opts,headers:h});if(r.status===401){localStorage.removeItem("ovpn_token");window.location.href="/login.html";throw new Error("Unauthorized")}if(!r.ok)throw new Error(`HTTP ${r.status}`);const ct=r.headers.get("Content-Type")||"";return ct.includes("application/json")?r.json():r.text()}
function logout(){fetch("/api/logout",{method:"POST",headers:{"Content-Type":"application/json",Authorization:`Bearer ${getToken()}`}}).catch(()=>{});localStorage.removeItem("ovpn_token");window.location.href="/login.html"}
const app=createApp({setup(){const activeTab=ref("dashboard"),serverRunning=ref(false),loading=ref(false),msg=ref(""),msgType=ref("ok"),pageLoading=ref(true),statusData=ref({total_connected:0,uptime:"",connected_clients:[]}),clients=ref([]),logs=ref([]),configText=ref(""),newClientName=ref(""),tabs=[{id:"dashboard",label:"Dashboard",icon:"layout-dashboard"},{id:"clients",label:"Clients",icon:"users"},{id:"logs",label:"Logs",icon:"scroll-text"},{id:"config",label:"Config",icon:"settings"}],connectedClients=computed(()=>statusData.value.connected_clients||[]),totalBytesIn=computed(()=>connectedClients.value.reduce((s,c)=>s+(c.bytes_in||0),0)),totalBytesOut=computed(()=>connectedClients.value.reduce((s,c)=>s+(c.bytes_out||0),0));
function flash(t,ty="ok"){msg.value=t;msgType.value=ty;setTimeout(()=>{msg.value=""},5000)}
function formatBytes(b){if(!b)return"0 B";const k=1024,s=["B","KB","MB","GB","TB"],i=Math.floor(Math.log(b)/Math.log(k));return parseFloat((b/Math.pow(k,i)).toFixed(1))+" "+s[i]}
async function fetchStatus(){try{const d=await api("/api/server/status");serverRunning.value=d.running;statusData.value=d}catch(e){}}
async function fetchClients(){try{const d=await api("/api/clients");clients.value=d.clients||[]}catch(e){}}
async function fetchLogs(){try{const d=await api("/api/server/logs?lines=100");logs.value=d.logs||[]}catch(e){}}
async function fetchConfig(){try{const d=await api("/api/server/config");configText.value=d.config||""}catch(e){}}
async function serverAction(a){loading.value=true;try{const d=await api(`/api/server/${a}`,{method:"POST"});flash(d.message||a,d.success?"ok":"err");setTimeout(fetchStatus,800)}catch(e){flash("Failed","err")}finally{loading.value=false}}
async function createClient(){const n=newClientName.value.trim();if(!n){flash("Enter client name","err");return}loading.value=true;try{const d=await api("/api/clients",{method:"POST",body:JSON.stringify({name:n})});flash(d.message,d.success?"ok":"err");if(d.success){newClientName.value="";await fetchClients()}}catch(e){flash("Failed","err")}finally{loading.value=false}}
async function revokeClient(n){if(!confirm(`Revoke "${n}"? This cannot be undone.`))return;loading.value=true;try{const d=await api(`/api/clients/${encodeURIComponent(n)}`,{method:"DELETE"});flash(d.message,d.success?"ok":"err");if(d.success)await fetchClients()}catch(e){flash("Failed","err")}finally{loading.value=false}}
function downloadClient(n){window.open(`/api/clients/${encodeURIComponent(n)}/download?token=${getToken()}`,"_blank")}
onMounted(async()=>{const t=getToken();if(!t){window.location.href="/login.html";return}let ok=false;for(let i=0;i<3;i++){try{const r=await fetch("/api/auth-check",{headers:{Authorization:`Bearer ${t}`}});if(r.status===200){ok=true;break}}catch(e){}await new Promise(r=>setTimeout(r,500))}if(!ok){window.location.href="/login.html";return}pageLoading.value=false;fetchStatus();fetchClients();await nextTick();lucide.createIcons()});
watch([activeTab,statusData,clients],async()=>{await nextTick();lucide.createIcons()});
watch(activeTab,(t)=>{if(t==="logs")fetchLogs();if(t==="config")fetchConfig()});
let timer=null;watch(activeTab,(t)=>{clearInterval(timer);if(t==="dashboard")timer=setInterval(()=>{fetchStatus();fetchClients()},15000)});
return{activeTab,tabs,pageLoading,serverRunning,loading,msg,msgType,statusData,clients,logs,configText,newClientName,connectedClients,totalBytesIn,totalBytesOut,fetchStatus,fetchClients,fetchLogs,fetchConfig,serverAction,createClient,revokeClient,downloadClient,formatBytes,logout}}});app.mount("#app")
''')

print("Frontend files written.")
PYINSTALLER

# ── Systemd service ──
echo "[4/5] Installing systemd service..."
cat > /etc/systemd/system/openvpn-webui.service << SERVICEEOF
[Unit]
Description=OpenVPN WebUI
After=network.target openvpn-server@server.service
Wants=openvpn-server@server.service

[Service]
Type=simple
User=root
WorkingDirectory=$INSTALL_DIR
ExecStart=/usr/bin/python3 $INSTALL_DIR/app.py
Restart=always
RestartSec=5
Environment=OVPN_WEBUI_HOST=$WEBUI_HOST
Environment=OVPN_WEBUI_PORT=$WEBUI_PORT
Environment=WEBUI_PASSWORD=$WEBUI_PASSWORD
SERVICEEOF

# Add CA passphrase if set
if [ -n "$CA_PASSPHRASE" ]; then
    echo "Environment=CA_PASSPHRASE=$CA_PASSPHRASE" >> /etc/systemd/system/openvpn-webui.service
fi

# Use drop-in for sensitive env vars
mkdir -p /etc/systemd/system/openvpn-webui.service.d
cat > /etc/systemd/system/openvpn-webui.service.d/override.conf << OVERRIDEEOF
[Service]
Environment=OVPN_WEBUI_HOST=$WEBUI_HOST
Environment=WEBUI_PASSWORD=$WEBUI_PASSWORD
OVERRIDEEOF
if [ -n "$CA_PASSPHRASE" ]; then
    echo "Environment=CA_PASSPHRASE=$CA_PASSPHRASE" >> /etc/systemd/system/openvpn-webui.service.d/override.conf
fi

# ── Start service ──
echo "[5/5] Starting service..."
systemctl daemon-reload
systemctl enable openvpn-webui
systemctl restart openvpn-webui

echo ""
echo "========================================"
echo "  Installation complete!"
echo "========================================"
echo ""
echo "  URL:      http://$(hostname -I | awk '{print $1}'):$WEBUI_PORT"
echo "  Password: $WEBUI_PASSWORD"
echo ""
echo "  Config:   $INSTALL_DIR"
echo "  Service:  systemctl status openvpn-webui"
echo "  Logs:     journalctl -u openvpn-webui -f"
echo ""
echo "  To change password:"
echo "    Edit /etc/systemd/system/openvpn-webui.service.d/override.conf"
echo "    Change WEBUI_PASSWORD= value, then:"
echo "    systemctl daemon-reload && systemctl restart openvpn-webui"
echo ""
