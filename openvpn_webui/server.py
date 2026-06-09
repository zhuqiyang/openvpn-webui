"""
OpenVPN WebUI - Server Management Module
Handles OpenVPN server status, start/stop/restart, logs, and config.
"""

import subprocess
import re
import os
from datetime import datetime

SERVICE_NAME = "openvpn-server@server"
STATUS_LOG = "/etc/openvpn/server/openvpn-status.log"
IPP_FILE = "/etc/openvpn/server/ipp.txt"
SERVER_CONF = "/etc/openvpn/server/server.conf"
PKI_DIR = "/root/openvpn-ca"


def run_cmd(cmd, timeout=30):
    """Run a shell command and return (returncode, stdout, stderr)."""
    try:
        result = subprocess.run(
            cmd, shell=True, capture_output=True, text=True, timeout=timeout
        )
        return result.returncode, result.stdout.strip(), result.stderr.strip()
    except subprocess.TimeoutExpired:
        return -1, "", "Command timed out"
    except Exception as e:
        return -1, "", str(e)


def get_server_status():
    """Get OpenVPN server running status and connected clients."""
    # Check if service is active
    code, stdout, _ = run_cmd(f"systemctl is-active {SERVICE_NAME}")
    running = (code == 0 and stdout == "active")

    # Parse status log for connected clients
    clients = parse_status_log() if running else []
    uptime = get_server_uptime() if running else ""

    return {
        "running": running,
        "uptime": uptime,
        "connected_clients": clients,
        "total_connected": len(clients),
    }


def parse_status_log():
    """Parse the OpenVPN status log to get connected client info."""
    if not os.path.exists(STATUS_LOG):
        return []

    clients = []
    try:
        with open(STATUS_LOG, "r") as f:
            content = f.read()

        in_client_list = False
        for line in content.split("\n"):
            line = line.strip()
            if line.startswith("HEADER,CLIENT_LIST"):
                in_client_list = True
                continue
            if line.startswith("HEADER,ROUTING_TABLE"):
                in_client_list = False
                continue
            if not in_client_list or not line.startswith("CLIENT_LIST,"):
                continue

            parts = line.split(",")
            if len(parts) >= 9:
                clients.append({
                    "name": parts[1],
                    "real_ip": parts[2],
                    "virtual_ip": parts[3],
                    "bytes_in": int(parts[5]) if parts[5].isdigit() else 0,
                    "bytes_out": int(parts[6]) if parts[6].isdigit() else 0,
                    "connected_since": parts[7],
                })
    except Exception:
        pass

    return clients


def get_server_uptime():
    """Get server uptime string from systemctl."""
    code, stdout, _ = run_cmd(
        f"systemctl show {SERVICE_NAME} --property=ActiveEnterTimestamp"
    )
    if code != 0 or not stdout:
        return ""

    # Parse timestamp like "ActiveEnterTimestamp=Mon 2026-06-09 10:30:00 UTC"
    match = re.search(r"=\w+\s+([\d\-]+)\s+([\d:]+)", stdout)
    if not match:
        return ""

    ts_str = f"{match.group(1)} {match.group(2)}"
    try:
        start = datetime.strptime(ts_str, "%Y-%m-%d %H:%M:%S")
        delta = datetime.now() - start
        hours, rem = divmod(int(delta.total_seconds()), 3600)
        minutes = rem // 60
        if hours > 0:
            return f"{hours}h {minutes}m"
        return f"{minutes}m"
    except Exception:
        return ""


def start_server():
    """Start the OpenVPN server."""
    code, stdout, stderr = run_cmd(f"systemctl start {SERVICE_NAME}")
    if code == 0:
        return {"success": True, "message": "Server started successfully"}
    return {"success": False, "message": stderr or stdout or "Failed to start"}


def stop_server():
    """Stop the OpenVPN server."""
    code, stdout, stderr = run_cmd(f"systemctl stop {SERVICE_NAME}")
    if code == 0:
        return {"success": True, "message": "Server stopped successfully"}
    return {"success": False, "message": stderr or stdout or "Failed to stop"}


def restart_server():
    """Restart the OpenVPN server."""
    code, stdout, stderr = run_cmd(f"systemctl restart {SERVICE_NAME}")
    if code == 0:
        return {"success": True, "message": "Server restarted successfully"}
    return {"success": False, "message": stderr or stdout or "Failed to restart"}


def get_server_logs(lines=50):
    """Get recent OpenVPN server logs via journalctl."""
    lines = min(max(int(lines), 1), 500)  # clamp 1-500
    code, stdout, _ = run_cmd(
        f"journalctl -u {SERVICE_NAME} --no-pager -n {lines} -o short-iso"
    )
    if code == 0:
        return {"logs": stdout.split("\n") if stdout else []}
    return {"logs": []}


def get_server_config():
    """Read and return the server configuration file."""
    if not os.path.exists(SERVER_CONF):
        return {"config": "", "error": "Config file not found"}

    try:
        with open(SERVER_CONF, "r") as f:
            return {"config": f.read()}
    except Exception as e:
        return {"config": "", "error": str(e)}


def get_server_stats():
    """Get global traffic stats from status log."""
    if not os.path.exists(STATUS_LOG):
        return {"global_stats": {}}

    stats = {}
    try:
        with open(STATUS_LOG, "r") as f:
            content = f.read()

        in_stats = False
        for line in content.split("\n"):
            line = line.strip()
            if line.startswith("GLOBAL_STATS"):
                in_stats = True
                continue
            if line.startswith("END") and in_stats:
                in_stats = False
                continue
            if in_stats and line.startswith("GLOBAL_STATS,"):
                parts = line.split(",")
                if len(parts) >= 3:
                    stats[parts[1]] = parts[2]
    except Exception:
        pass

    # Also read ipp.txt for IP assignments
    ipp_entries = {}
    if os.path.exists(IPP_FILE):
        try:
            with open(IPP_FILE, "r") as f:
                for line in f:
                    line = line.strip()
                    if "," in line:
                        name, ip = line.split(",", 1)
                        ipp_entries[name] = ip.rstrip(",")
        except Exception:
            pass

    return {
        "global_stats": stats,
        "ipp_assignments": ipp_entries,
    }
