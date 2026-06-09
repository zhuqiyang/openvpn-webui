# OpenVPN WebUI

A lightweight web management interface for OpenVPN server. Pure Python stdlib, zero external dependencies.

> 中文文档：[README.md](README.md)

## Features

- **Dashboard** — Server status, connected clients, traffic statistics
- **Client Management** — Create/revoke certificates, download .ovpn config files
- **Log Viewer** — View OpenVPN server logs in real-time
- **Config Viewer** — Browse server configuration
- **Authentication** — Token-based login, protect the admin interface

## Tech Stack

| Layer | Technology |
|-------|------------|
| Backend | Python 3 (stdlib: `http.server`) |
| Frontend | Vue 3 + Tailwind CSS (CDN) |
| Icons | Lucide |
| Deployment | systemd service |

## Quick Deploy

> **Prerequisites:** Ubuntu/Debian, Python 3, OpenVPN + EasyRSA PKI configured

```bash
# 1. Copy install script to target machine
scp install.sh root@server:/tmp/

# 2. Run installer
sudo bash /tmp/install.sh

# Custom configuration
sudo CA_PASSPHRASE=myCApass WEBUI_PASSWORD=myPass123 WEBUI_HOST=0.0.0.0 bash /tmp/install.sh
```

After install, visit `http://<server-ip>:8080`, default password `admin`.

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `WEBUI_PASSWORD` | `admin` | Login password |
| `WEBUI_HOST` | `127.0.0.1` | Bind address |
| `WEBUI_PORT` | `8080` | Listen port |
| `CA_PASSPHRASE` | (empty) | CA private key password |
| `PKI_DIR` | `/root/openvpn-ca` | EasyRSA PKI directory |

## Project Structure

```
/opt/openvpn-webui/
├── app.py                      # Main entry point
├── openvpn_webui/
│   ├── __init__.py
│   ├── auth.py                 # Authentication module
│   ├── server.py               # Server management
│   └── clients.py              # Client management
├── templates/
│   ├── index.html              # Main page
│   └── login.html              # Login page
├── static/
│   └── app.js                  # Vue frontend app
├── clients/                    # Generated .ovpn files
├── install.sh                  # One-click installer
├── README.md                   # Chinese docs
└── README.en.md                # English docs
```

## API

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/server/status` | Server status |
| `POST` | `/api/server/start` | Start server |
| `POST` | `/api/server/stop` | Stop server |
| `POST` | `/api/server/restart` | Restart server |
| `GET` | `/api/server/logs` | Server logs |
| `GET` | `/api/server/config` | Server config |
| `GET` | `/api/clients` | Client list |
| `POST` | `/api/clients` | Create client |
| `DELETE` | `/api/clients/<name>` | Revoke client |
| `GET` | `/api/clients/<name>/download` | Download ovpn config |
| `POST` | `/api/login` | Login |
| `POST` | `/api/logout` | Logout |

## Common Commands

```bash
# Check service status
systemctl status openvpn-webui

# Restart service
systemctl restart openvpn-webui

# View logs
journalctl -u openvpn-webui -f

# Change password (restart after edit)
vi /etc/systemd/system/openvpn-webui.service.d/override.conf
# Edit WEBUI_PASSWORD= value, then:
systemctl daemon-reload && systemctl restart openvpn-webui

# Allow external access
# Set WEBUI_HOST=0.0.0.0 in override.conf, then restart
```

## License

MIT
