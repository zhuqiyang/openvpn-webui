"""
OpenVPN WebUI - Client Management Module
Handles client certificate creation, revocation, listing, and .ovpn generation.
"""

import os
import re
import subprocess
from datetime import datetime

PKI_DIR = "/root/openvpn-ca"
EASYRSA = os.path.join(PKI_DIR, "easyrsa")
CLIENTS_DIR = "/opt/openvpn-webui/clients"
CA_CERT = "/etc/openvpn/server/ca.crt"
TA_KEY = "/etc/openvpn/server/ta.key"
SERVER_IP_FILE = "/opt/openvpn-webui/server_ip.txt"
CA_PASSPHRASE = os.environ.get("CA_PASSPHRASE", "")


def _easyrsa_env():
    """Build environment dict for easyrsa commands."""
    env = os.environ.copy()
    env["EASYRSA_BATCH"] = "1"
    if CA_PASSPHRASE:
        env["EASYRSA_PASSIN"] = f"pass:{CA_PASSPHRASE}"
    return env


def run_cmd(cmd, cwd=None, timeout=60, env=None):
    """Run a shell command and return (returncode, stdout, stderr)."""
    try:
        result = subprocess.run(
            cmd, shell=True, capture_output=True, text=True,
            timeout=timeout, cwd=cwd, env=env
        )
        return result.returncode, result.stdout.strip(), result.stderr.strip()
    except subprocess.TimeoutExpired:
        return -1, "", "Command timed out"
    except Exception as e:
        return -1, "", str(e)


def _validate_name(name):
    """Validate client name - only alphanumeric, hyphens, underscores."""
    if not name or len(name) > 32:
        return False
    return bool(re.match(r'^[a-zA-Z0-9][a-zA-Z0-9\-_]*$', name))


def _get_server_ip():
    """Get the server's public/primary IP address."""
    # Try cached IP first
    if os.path.exists(SERVER_IP_FILE):
        try:
            with open(SERVER_IP_FILE, "r") as f:
                cached = f.read().strip()
                if cached:
                    return cached
        except Exception:
            pass

    # Detect primary IP
    code, stdout, _ = run_cmd("ip -4 addr show scope global | grep inet | head -1")
    if code == 0 and stdout:
        match = re.search(r'inet\s+([\d.]+)', stdout)
        if match:
            ip = match.group(1)
            # Cache it
            try:
                with open(SERVER_IP_FILE, "w") as f:
                    f.write(ip)
            except Exception:
                pass
            return ip
    return "127.0.0.1"


def list_clients():
    """List all clients with their certificate status and online status."""
    clients = {}

    # 1. Read PKI index to get issued certificates
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    if os.path.exists(index_file):
        try:
            with open(index_file, "r") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    # Format: flag | notafter | serial | filename | DN
                    parts = line.split("\t")
                    if len(parts) < 5:
                        continue

                    flag = parts[0].strip()
                    # DN may be in parts[4] or parts[5] depending on tab count
                    cn_match = None
                    for p in parts[3:]:
                        cn_match = re.search(r'/CN=([^/]+)', p)
                        if cn_match:
                            break
                    if not cn_match:
                        continue
                    name = cn_match.group(1)

                    # Determine status from flag
                    cert_status = "active"
                    if flag.startswith("R"):
                        cert_status = "revoked"
                    elif flag.startswith("E"):
                        cert_status = "expired"

                    # Serial: find the hex field (32+ chars)
                    serial = ""
                    for p in parts:
                        ps = p.strip()
                        if len(ps) >= 30 and all(c in '0123456789ABCDEFabcdef' for c in ps):
                            serial = ps
                            break

                    clients[name] = {
                        "name": name,
                        "cert_status": cert_status,
                        "serial": serial,
                        "expires": parts[1].strip() if len(parts) > 1 else "",
                    }
        except Exception:
            pass

    # 2. Check online status from status log
    status_log = "/etc/openvpn/server/openvpn-status.log"
    online_clients = {}
    if os.path.exists(status_log):
        try:
            with open(status_log, "r") as f:
                content = f.read()
            in_section = False
            for line in content.split("\n"):
                line = line.strip()
                if line.startswith("HEADER,CLIENT_LIST"):
                    in_section = True
                    continue
                if line.startswith("HEADER,ROUTING_TABLE"):
                    in_section = False
                    continue
                if not in_section or not line.startswith("CLIENT_LIST,"):
                    continue
                parts = line.split(",")
                if len(parts) >= 9:
                    online_clients[parts[1]] = {
                        "virtual_ip": parts[3],
                        "real_ip": parts[2],
                        "bytes_in": int(parts[5]) if parts[5].isdigit() else 0,
                        "bytes_out": int(parts[6]) if parts[6].isdigit() else 0,
                        "connected_since": parts[7],
                    }
        except Exception:
            pass

    # 3. Check ipp.txt for IP assignments
    ipp_file = "/etc/openvpn/server/ipp.txt"
    ipp_entries = {}
    if os.path.exists(ipp_file):
        try:
            with open(ipp_file, "r") as f:
                for line in f:
                    line = line.strip()
                    if "," in line:
                        name, ip = line.split(",", 1)
                        ipp_entries[name] = ip.rstrip(",")
        except Exception:
            pass

    # 4. Merge all data
    result = []
    for name, info in clients.items():
        entry = dict(info)
        entry["has_ovpn"] = os.path.exists(os.path.join(CLIENTS_DIR, f"{name}.ovpn"))

        if name in online_clients:
            entry["status"] = "online"
            entry["virtual_ip"] = online_clients[name]["virtual_ip"]
            entry["traffic"] = {
                "bytes_in": online_clients[name]["bytes_in"],
                "bytes_out": online_clients[name]["bytes_out"],
            }
            entry["connected_since"] = online_clients[name]["connected_since"]
        else:
            entry["status"] = entry["cert_status"]  # offline or revoked
            entry["virtual_ip"] = ipp_entries.get(name, "")
            entry["traffic"] = {"bytes_in": 0, "bytes_out": 0}
            entry["connected_since"] = ""

        result.append(entry)

    # Sort: online first, then by name
    result.sort(key=lambda x: (0 if x["status"] == "online" else 1, x["name"]))
    return {"clients": result}


def create_client(name):
    """Create a new client certificate and generate .ovpn file."""
    if not _validate_name(name):
        return {"success": False, "message": "Invalid client name. Use only letters, numbers, hyphens, and underscores (max 32 chars)."}

    # Check if client already exists
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    if os.path.exists(index_file):
        try:
            with open(index_file, "r") as f:
                for line in f:
                    if f"/CN={name}" in line:
                        return {"success": False, "message": f"Client '{name}' already exists."}
        except Exception:
            pass

    # Build client certificate via easyrsa
    code, stdout, stderr = run_cmd(
        f"./easyrsa build-client-full {name} nopass",
        cwd=PKI_DIR, timeout=300, env=_easyrsa_env()
    )
    combined = f"{stdout}\n{stderr}"

    # Verify by checking if output files actually exist (best success indicator)
    cert_path = os.path.join(PKI_DIR, "pki", "issued", f"{name}.crt")
    key_path = os.path.join(PKI_DIR, "pki", "private", f"{name}.key")

    if os.path.exists(cert_path) and os.path.exists(key_path):
        pass  # Success — files created
    elif code != 0:
        # Extract real error (skip OpenSSL progress noise)
        real_errors = []
        for line in combined.split("\n"):
            line = line.strip()
            if not line:
                continue
            # Skip OpenSSL key generation progress lines
            if all(c in '.+* ' for c in line):
                continue
            # Skip known benign messages
            if "-----" in line:
                continue
            real_errors.append(line)

        error_msg = "; ".join(real_errors[-5:]) if real_errors else "Unknown error"

        if "already exists" in combined.lower():
            return {"success": False, "message": f"Client '{name}' already exists in PKI."}
        else:
            return {"success": False, "message": f"Certificate creation failed: {error_msg}"}

    # Generate .ovpn file
    try:
        ovpn_content = generate_ovpn(name)
        os.makedirs(CLIENTS_DIR, exist_ok=True)
        ovpn_path = os.path.join(CLIENTS_DIR, f"{name}.ovpn")
        with open(ovpn_path, "w") as f:
            f.write(ovpn_content)
    except Exception as e:
        return {"success": False, "message": f"OVPN file generation failed: {str(e)}"}

    return {"success": True, "message": f"Client '{name}' created successfully.", "name": name}


def revoke_client(name):
    """Revoke a client certificate."""
    if not _validate_name(name):
        return {"success": False, "message": "Invalid client name."}

    # Check client exists in PKI
    index_file = os.path.join(PKI_DIR, "pki", "index.txt")
    exists = False
    is_revoked = False
    if os.path.exists(index_file):
        try:
            with open(index_file, "r") as f:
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

    # Revoke via easyrsa
    code, stdout, stderr = run_cmd(
        f"./easyrsa revoke {name}",
        cwd=PKI_DIR, timeout=120, env=_easyrsa_env()
    )
    if code != 0:
        return {"success": False, "message": f"Revocation failed: {stderr or stdout}"}

    # Generate new CRL
    code, stdout, stderr = run_cmd(
        "./easyrsa gen-crl",
        cwd=PKI_DIR, timeout=120, env=_easyrsa_env()
    )
    if code != 0:
        # Non-fatal - revocation succeeded even if CRL gen fails
        return {"success": True, "message": f"Client '{name}' revoked (CRL generation warning).", "name": name}

    # Copy CRL to server dir
    run_cmd("cp /root/openvpn-ca/pki/crl.pem /etc/openvpn/server/")

    # Remove the .ovpn file
    ovpn_path = os.path.join(CLIENTS_DIR, f"{name}.ovpn")
    if os.path.exists(ovpn_path):
        os.remove(ovpn_path)

    return {"success": True, "message": f"Client '{name}' revoked successfully.", "name": name}


def generate_ovpn(name):
    """Generate the .ovpn client configuration file content."""
    # Read server certs/keys
    def read_file(path):
        with open(path, "r") as f:
            return f.read().strip()

    ca_cert = read_file(os.path.join(PKI_DIR, "pki", "ca.crt"))
    client_cert = read_file(os.path.join(PKI_DIR, "pki", "issued", f"{name}.crt"))
    client_key = read_file(os.path.join(PKI_DIR, "pki", "private", f"{name}.key"))
    ta_key = read_file(TA_KEY)
    server_ip = _get_server_ip()

    # Extract cert portion (between BEGIN/END CERTIFICATE)
    def extract_cert(content):
        match = re.search(
            r'(-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----)',
            content, re.DOTALL
        )
        return match.group(1) if match else content

    # Extract key portion
    def extract_key(content):
        match = re.search(
            r'(-----BEGIN PRIVATE KEY-----.*?-----END PRIVATE KEY-----)',
            content, re.DOTALL
        )
        return match.group(1) if match else content

    # Extract ta key
    def extract_ta(content):
        # ta.key may be full or just the key part
        match = re.search(
            r'(-----BEGIN OpenVPN Static key V1-----.*?-----END OpenVPN Static key V1-----)',
            content, re.DOTALL
        )
        return match.group(1) if match else content

    return f"""client
dev tun
proto udp
remote {server_ip} 1194
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-256-CBC
auth SHA256
verb 3
<ca>
{extract_cert(ca_cert)}
</ca>
<cert>
{extract_cert(client_cert)}
</cert>
<key>
{extract_key(client_key)}
</key>
<tls-auth>
{extract_ta(ta_key)}
</tls-auth>
key-direction 1
"""


def get_ovpn_path(name):
    """Get the path to a client's .ovpn file."""
    ovpn_path = os.path.join(CLIENTS_DIR, f"{name}.ovpn")
    if os.path.exists(ovpn_path):
        return ovpn_path
    return None
