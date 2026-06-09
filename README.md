# OpenVPN WebUI

轻量级 OpenVPN 服务器 Web 管理界面，纯 Python 标准库实现，零外部依赖。

> English version: [README.en.md](README.en.md)

## 功能

- **仪表盘** — 服务器运行状态、在线客户端、流量统计
- **客户端管理** — 创建/吊销证书、下载 .ovpn 配置文件
- **日志查看** — 实时查看 OpenVPN 服务器日志
- **配置查看** — 浏览服务器配置文件
- **登录认证** — Token 认证，保护管理界面

## 技术栈

| 层 | 技术 |
|----|------|
| 后端 | Python 3 (stdlib: `http.server`) |
| 前端 | Vue 3 + Tailwind CSS (CDN) |
| 图标 | Lucide |
| 部署 | systemd service |

## 快速部署

> **前提条件:** Ubuntu/Debian, Python 3, OpenVPN + EasyRSA PKI 已配置

```bash
# 1. 拷贝安装脚本到目标机器
scp install.sh root@server:/tmp/

# 2. 执行安装
sudo bash /tmp/install.sh

# 自定义配置
sudo CA_PASSPHRASE=myCApass WEBUI_PASSWORD=myPass123 WEBUI_HOST=0.0.0.0 bash /tmp/install.sh
```

安装后访问 `http://<server-ip>:8080`，默认密码 `admin`。

### 环境变量

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `WEBUI_PASSWORD` | `admin` | 登录密码 |
| `WEBUI_HOST` | `127.0.0.1` | 监听地址 |
| `WEBUI_PORT` | `8080` | 监听端口 |
| `CA_PASSPHRASE` | 空 | CA 私钥密码 |
| `PKI_DIR` | `/root/openvpn-ca` | EasyRSA PKI 目录 |

## 目录结构

```
/opt/openvpn-webui/
├── app.py                      # 主入口
├── openvpn_webui/
│   ├── __init__.py
│   ├── auth.py                 # 认证模块
│   ├── server.py               # 服务器管理
│   └── clients.py              # 客户端管理
├── templates/
│   ├── index.html              # 主页面
│   └── login.html              # 登录页
├── static/
│   └── app.js                  # Vue 前端应用
├── clients/                    # 生成的 .ovpn 文件
├── install.sh                  # 一键安装脚本
├── README.md                   # 中文文档
└── README.en.md                # English docs
```

## API

| 方法 | 路径 | 说明 |
|------|------|------|
| `GET` | `/api/server/status` | 服务器状态 |
| `POST` | `/api/server/start` | 启动服务器 |
| `POST` | `/api/server/stop` | 停止服务器 |
| `POST` | `/api/server/restart` | 重启服务器 |
| `GET` | `/api/server/logs` | 服务器日志 |
| `GET` | `/api/server/config` | 服务器配置 |
| `GET` | `/api/clients` | 客户端列表 |
| `POST` | `/api/clients` | 创建客户端 |
| `DELETE` | `/api/clients/<name>` | 吊销客户端 |
| `GET` | `/api/clients/<name>/download` | 下载 ovpn 配置 |
| `POST` | `/api/login` | 登录 |
| `POST` | `/api/logout` | 退出 |

## 常用命令

```bash
# 查看服务状态
systemctl status openvpn-webui

# 重启服务
systemctl restart openvpn-webui

# 查看日志
journalctl -u openvpn-webui -f

# 修改密码（修改后重启）
vi /etc/systemd/system/openvpn-webui.service.d/override.conf
# 修改 WEBUI_PASSWORD= 的值，然后:
systemctl daemon-reload && systemctl restart openvpn-webui

# 允许外部访问
# 在 override.conf 中设置 WEBUI_HOST=0.0.0.0，然后重启
```

## 许可证

MIT
