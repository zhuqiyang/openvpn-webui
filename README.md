# OpenVPN WebUI

一个轻量级的 OpenVPN 服务器 Web 管理界面，纯 Python 标准库实现，零外部依赖。

*A lightweight web management interface for OpenVPN server. Pure Python stdlib, zero external dependencies.*

---

## 功能 | Features

- **仪表盘** — 服务器运行状态、在线客户端、流量统计
- **客户端管理** — 创建/吊销证书、下载 .ovpn 配置文件
- **日志查看** — 实时查看 OpenVPN 服务器日志
- **配置查看** — 浏览服务器配置文件
- **登录认证** — Token 认证，保护管理界面

---

- **Dashboard** — Server status, connected clients, traffic stats
- **Client Management** — Create/revoke certs, download .ovpn config files
- **Log Viewer** — View OpenVPN server logs in real-time
- **Config Viewer** — Browse server configuration
- **Authentication** — Token-based login, protect the admin interface

## 技术栈 | Tech Stack

| 层 Layer | 技术 Technology |
|-----------|-----------------|
| 后端 Backend | Python 3 (stdlib: `http.server`) |
| 前端 Frontend | Vue 3 + Tailwind CSS (CDN) |
| 图标 Icons | Lucide |
| 部署 Deploy | systemd service |

## 快速部署 | Quick Deploy

> **前提条件 Prerequisites:** Ubuntu/Debian, Python 3, OpenVPN + EasyRSA PKI 已配置

```bash
# 1. 拷贝安装脚本到目标机器
scp install.sh root@server:/tmp/

# 2. 执行安装
sudo bash /tmp/install.sh

# 自定义配置 Custom config
sudo CA_PASSPHRASE=myCApass WEBUI_PASSWORD=myPass123 WEBUI_HOST=0.0.0.0 bash /tmp/install.sh
```

安装后访问 `http://<server-ip>:8080`，默认密码 `admin`。

*After install, visit `http://<server-ip>:8080`, default password `admin`.*

### 环境变量 | Environment Variables

| 变量 Variable | 默认 Default | 说明 Description |
|---------------|-------------|-------------------|
| `WEBUI_PASSWORD` | `admin` | 登录密码 / *Login password* |
| `WEBUI_HOST` | `127.0.0.1` | 监听地址 / *Bind address* |
| `WEBUI_PORT` | `8080` | 监听端口 / *Listen port* |
| `CA_PASSPHRASE` | (空 empty) | CA 私钥密码 / *CA private key password* |
| `PKI_DIR` | `/root/openvpn-ca` | EasyRSA PKI 目录 |

## 目录结构 | Project Structure

```
/opt/openvpn-webui/
├── app.py                      # 主入口 / Main entry point
├── openvpn_webui/
│   ├── __init__.py
│   ├── auth.py                 # 认证模块 / Authentication
│   ├── server.py               # 服务器管理 / Server management
│   └── clients.py              # 客户端管理 / Client management
├── templates/
│   ├── index.html              # 主页面 / Main page
│   └── login.html              # 登录页 / Login page
├── static/
│   └── app.js                  # Vue 前端应用
├── clients/                    # 生成的 .ovpn 文件 / Generated ovpn files
├── install.sh                  # 一键安装脚本 / One-click installer
└── README.md
```

## API

| 方法 Method | 路径 Path | 说明 Description |
|-------------|-----------|-------------------|
| `GET` | `/api/server/status` | 服务器状态 / *Server status* |
| `POST` | `/api/server/start` | 启动服务器 / *Start server* |
| `POST` | `/api/server/stop` | 停止服务器 / *Stop server* |
| `POST` | `/api/server/restart` | 重启服务器 / *Restart server* |
| `GET` | `/api/server/logs` | 服务器日志 / *Server logs* |
| `GET` | `/api/server/config` | 服务器配置 / *Server config* |
| `GET` | `/api/clients` | 客户端列表 / *Client list* |
| `POST` | `/api/clients` | 创建客户端 / *Create client* |
| `DELETE` | `/api/clients/<name>` | 吊销客户端 / *Revoke client* |
| `GET` | `/api/clients/<name>/download` | 下载 ovpn / *Download ovpn* |
| `POST` | `/api/login` | 登录 / *Login* |
| `POST` | `/api/logout` | 退出 / *Logout* |

## 常用命令 | Common Commands

```bash
# 查看服务状态
systemctl status openvpn-webui

# 重启服务
systemctl restart openvpn-webui

# 查看日志
journalctl -u openvpn-webui -f

# 修改密码 (修改后重启)
# Change password (restart after edit)
vi /etc/systemd/system/openvpn-webui.service.d/override.conf
# 改 WEBUI_PASSWORD= 那行, then:
systemctl daemon-reload && systemctl restart openvpn-webui

# 允许外部访问 (改为监听所有接口)
# Allow external access (listen on all interfaces)
# 改 WEBUI_HOST=0.0.0.0 in override.conf, then restart
```

## 许可证 | License

MIT
