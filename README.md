# sing-box-reality-lite

> Minimalist, panel-free, account-free `sing-box` (`VLESS + Reality + xtls-rprx-vision`) one-click Linux deployment script.

一款专为自用打造的 **极简、无网页面板、无数据库、无账号系统** 的 `sing-box` 一键部署脚本，兼容 **Ubuntu / Debian / CentOS / Rocky / AlmaLinux**（支持 `amd64` / `arm64` / `armv7`）。

---

## 核心特点

- **纯官方内核**：直接拉取 GitHub 官方最新版 `SagerNet/sing-box` 二进制，不装任何面板或后台，内存占用极低，减少被扫后台漏洞的风险。
- **VLESS + Reality + xtls-rprx-vision**：纯 TCP 传输防 UDP QoS 限速，无需购买域名和申请 SSL 证书，自动伪装目标站点（默认 `www.microsoft.com:443`）。
- **端口冲突智能处理**：默认 `443`，若已被 Nginx 等占用会提示或自动切换 `10000-60000` 随机端口；也支持 `--port random` 直接避开 `443`。
- **全自动凭证与校验**：自动生成 `UUID`、Reality `PrivateKey/PublicKey` 密钥对、8 位十六进制 `ShortId`，生成极简 `/etc/sing-box/config.json` 并调用 `sing-box check` 校验语法。
- **开箱优化**：自动开启 Linux 内核 **TCP BBR** 拥塞控制，配置 `systemd` 守护与开机自启，自动在 `ufw` / `firewalld` 放行对应端口（不动原有其他防火墙规则）。
- **即装即用输出**：终端直接输出连接参数、标准 `vless://` 链接、终端二维码（需系统支持 `qrencode`）以及 **Clash Party / Mihomo YAML 节点片段**。

---

## 安全性说明（小白必看）

1. **为什么链接里写着 `encryption=none`，它安全吗？**
   - **非常安全，全程都是高强度加密！**
   - 这里的 `encryption=none` 只是 VLESS 协议规定不额外做一层多余的二次加密，真正的加密由外层的 **TLS 1.3 + X25519 Reality + Vision** 全程扛起（跟银行、微软官网同一级别的加密强度），中间网络和运营商看到的只是你像在访问微软官网，看不到任何实际内容。
2. **如何防止节点链接被别人拿走？**
   - 永远只把你自己的配置保存在**本地电脑或手机里**（例如 Clash Party 直接导入本地 YAML 文件），**不要把私有 `vless://` 链接粘贴到网上陌生的「在线订阅转换」网站**，以免泄露节点 IP 和密钥。
   - 服务端私钥 `PrivateKey` 只保存在服务器 `/etc/sing-box/config.json`（权限 `600`），永远不要发给任何人；分享给自己的其他设备只需要 `UUID`、`PublicKey`、`ShortId` 即可。

---

## 一行命令安装

### 1. 默认安装（监听 443 端口，伪装 `www.microsoft.com:443`）

```bash
curl -fsSL https://raw.githubusercontent.com/Wolf-Totem/sing-box-reality-lite/main/install.sh | sudo bash
```

### 2. 直接使用随机高位端口（推荐给已有 Nginx 或不想开 443 的机器）

```bash
curl -fsSL https://raw.githubusercontent.com/Wolf-Totem/sing-box-reality-lite/main/install.sh | sudo bash -s -- --port random --sni www.microsoft.com:443
```

### 3. 自定义伪装目标或指定端口

```bash
curl -fsSL https://raw.githubusercontent.com/Wolf-Totem/sing-box-reality-lite/main/install.sh | sudo bash -s -- --sni www.apple.com:443 --port 20443 --name My-Reality
```

---

## 脚本参数说明

| 参数 | 说明 | 默认值 |
| --- | --- | --- |
| `-s, --sni <host[:port]>` | Reality 伪装目标域名与握手端口 | `www.microsoft.com:443` |
| `-p, --port <1-65535\|random>` | 服务端监听 TCP 端口（填 `random` 直接随机 `10000-60000`） | `443` |
| `--auto-port` | 目标端口被占用时不交互询问，直接自动分配随机高位端口 | 关闭 |
| `--name <备注名>` | 分享链接和 YAML 中的节点名称 | `Reality-<服务器IP>` |
| `--version <版本号>` | 手动指定 `sing-box` 版本（如 `1.14.10`） | 自动获取官方最新版 |
| `--uninstall` | 彻底卸载服务、清理配置与对应防火墙端口 | - |

---

## 客户端导入指南

- **Clash Party / Clash Verge Rev / Mihomo（推荐本地离线配置）**：
  - 安装脚本会在末尾直接打印一段完整的 `proxies` 节点 YAML，复制到本地 `.yaml` 配置文件里直接导入客户端即可，**无需走任何第三方订阅转换**。
- **v2rayN / v2rayNG / Shadowrocket（小火箭）**：
  - 直接复制脚本输出的 `vless://...` 链接粘贴导入，或手机扫描终端打印的二维码即可。

---

## 彻底卸载清理

### 方式一：通过脚本卸载（推荐）

```bash
curl -fsSL https://raw.githubusercontent.com/Wolf-Totem/sing-box-reality-lite/main/install.sh | sudo bash -s -- --uninstall
```

### 方式二：离线一键彻底卸载命令（不依赖网络）

```bash
sudo bash -c 'P=$(awk -F= "/^LISTEN_PORT=/{print \$2}" /etc/sing-box/.deploy-meta 2>/dev/null); systemctl stop sing-box 2>/dev/null || true; systemctl disable sing-box 2>/dev/null || true; rm -f /etc/systemd/system/sing-box.service; systemctl daemon-reload; if [[ "$P" =~ ^[0-9]+$ ]]; then ufw status 2>/dev/null | grep -qi "Status: active" && ufw delete allow "${P}/tcp" >/dev/null 2>&1 || true; systemctl is-active --quiet firewalld 2>/dev/null && firewall-cmd --permanent --remove-port="${P}/tcp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 || true; fi; rm -rf /usr/local/bin/sing-box /etc/sing-box /etc/sysctl.d/99-sing-box-bbr.conf; echo "sing-box 已彻底卸载清理完成"'
```

---

## 常用运维命令

```bash
# 查看运行状态
systemctl status sing-box

# 查看最近日志
journalctl -u sing-box -n 50 --no-pager

# 校验配置文件语法
sing-box check -c /etc/sing-box/config.json
```

## License

[MIT](./LICENSE)
