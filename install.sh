#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# sing-box-reality-lite
# 极简、无面板、无账号的 sing-box (VLESS + Reality + xtls-rprx-vision) 一键部署脚本
# 兼容系统: Ubuntu / Debian / CentOS / Rocky / AlmaLinux
# ==============================================================================

BIN_PATH="/usr/local/bin/sing-box"
CONF_DIR="/etc/sing-box"
CONF_FILE="${CONF_DIR}/config.json"
META_FILE="${CONF_DIR}/.deploy-meta"
SERVICE_FILE="/etc/systemd/system/sing-box.service"
BBR_SYSCTL_FILE="/etc/sysctl.d/99-sing-box-bbr.conf"

DEFAULT_SNI="www.microsoft.com:443"
DEFAULT_PORT="443"

SNI_INPUT="${SNI:-$DEFAULT_SNI}"
PORT_INPUT="${PORT:-$DEFAULT_PORT}"
NODE_NAME="${NODE_NAME:-}"
AUTO_PORT="${AUTO_PORT:-0}"
SING_BOX_VERSION="${SING_BOX_VERSION:-}"
ACTION="install"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

usage() {
  cat <<'EOF'
用法:
  bash install.sh [选项] [伪装域名[:端口]]

选项:
  -s, --sni <host[:port]>     指定 Reality 伪装目标 SNI（默认: www.microsoft.com:443）
  -p, --port <1-65535|random> 指定监听端口（默认: 443；填 random 直接分配 10000-60000 随机端口）
  --auto-port                 端口被占用时不再询问，自动随机选择 10000-60000 空闲端口
  --name <备注名>              自定义分享链接与 YAML 配置中的节点名称
  --version <版本号>           指定 sing-box 版本（如 1.14.10，默认自动获取官方最新版）
  --uninstall                 彻底卸载 sing-box、配置、服务及对应防火墙放行规则
  -h, --help                  显示本帮助信息

示例:
  bash install.sh
  bash install.sh --port random --sni www.microsoft.com:443
  bash install.sh --sni www.apple.com:443 --port 443
  bash install.sh -s swdist.apple.com -p 20443 --auto-port
  bash install.sh --uninstall
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -s|--sni)
        [[ $# -lt 2 ]] && { log_error "$1 缺少参数"; exit 1; }
        SNI_INPUT="$2"
        shift 2
        ;;
      -p|--port)
        [[ $# -lt 2 ]] && { log_error "$1 缺少参数"; exit 1; }
        PORT_INPUT="$2"
        shift 2
        ;;
      --name)
        [[ $# -lt 2 ]] && { log_error "$1 缺少参数"; exit 1; }
        NODE_NAME="$2"
        shift 2
        ;;
      --auto-port)
        AUTO_PORT="1"
        shift
        ;;
      --version)
        [[ $# -lt 2 ]] && { log_error "$1 缺少参数"; exit 1; }
        SING_BOX_VERSION="${2#v}"
        shift 2
        ;;
      --uninstall)
        ACTION="uninstall"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        log_error "未知参数: $1"
        usage
        exit 1
        ;;
      *)
        SNI_INPUT="$1"
        shift
        ;;
    esac
  done
}

require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    log_error "请使用 root 权限运行本脚本（例如在命令前加 sudo）。"
    exit 1
  fi
}

is_valid_port() {
  local p="$1"
  [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 ))
}

parse_sni() {
  local raw="$SNI_INPUT"
  raw="${raw#https://}"
  raw="${raw#http://}"
  raw="${raw%%/*}"

  if [[ "$raw" == *:* ]]; then
    SNI_HOST="${raw%%:*}"
    SNI_PORT="${raw##*:}"
  else
    SNI_HOST="$raw"
    SNI_PORT="443"
  fi

  if [[ -z "$SNI_HOST" || ! "$SNI_HOST" =~ ^[A-Za-z0-9.-]+$ ]]; then
    log_error "无效的伪装目标域名 (SNI): ${SNI_INPUT}"
    exit 1
  fi
  if ! is_valid_port "$SNI_PORT"; then
    log_error "无效的伪装目标端口: ${SNI_PORT}"
    exit 1
  fi
}

install_dependencies() {
  log_info "检查并安装基础依赖 (curl, openssl, jq, tar, qrencode)..."
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl openssl jq tar ca-certificates iproute2
    apt-get install -y -qq qrencode >/dev/null 2>&1 || log_warn "qrencode 安装失败，将跳过二维码输出（不影响核心服务）。"
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q curl openssl jq tar ca-certificates iproute
    dnf install -y -q qrencode >/dev/null 2>&1 || {
      dnf install -y -q epel-release >/dev/null 2>&1 && dnf install -y -q qrencode >/dev/null 2>&1 || true
    }
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q curl openssl jq tar ca-certificates iproute
    yum install -y -q qrencode >/dev/null 2>&1 || {
      yum install -y -q epel-release >/dev/null 2>&1 && yum install -y -q qrencode >/dev/null 2>&1 || true
    }
  else
    log_error "未识别的包管理器（仅支持 apt / dnf / yum）。"
    exit 1
  fi

  for cmd in curl openssl jq tar; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      log_error "必需依赖 ${cmd} 未安装成功。"
      exit 1
    fi
  done
  log_ok "基础依赖已就绪。"
}

is_port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -tln "sport = :${port}" 2>/dev/null | tail -n +2 | grep -q .
  elif command -v netstat >/dev/null 2>&1; then
    netstat -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
  else
    return 1
  fi
}

show_port_owner() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -tlnp "sport = :${port}" 2>/dev/null | tail -n +2 || true
  fi
}

pick_random_port() {
  local candidate
  for _ in $(seq 1 50); do
    if command -v shuf >/dev/null 2>&1; then
      candidate="$(shuf -i 10000-60000 -n 1)"
    else
      candidate="$(( (RANDOM * 32768 + RANDOM) % 50001 + 10000 ))"
    fi
    if ! is_port_in_use "$candidate"; then
      echo "$candidate"
      return 0
    fi
  done
  log_error "无法自动找到可用随机端口，请通过 --port 手动指定。"
  exit 1
}

select_listen_port() {
  local port_lower
  port_lower="$(printf '%s' "$PORT_INPUT" | tr '[:upper:]' '[:lower:]')"

  if [[ "$port_lower" == "random" ]]; then
    LISTEN_PORT="$(pick_random_port)"
    log_ok "已随机选择空闲高位端口: ${LISTEN_PORT}"
    return 0
  fi

  if ! is_valid_port "$PORT_INPUT"; then
    log_error "监听端口无效: ${PORT_INPUT}（范围 1-65535 或 random）"
    exit 1
  fi

  LISTEN_PORT="$PORT_INPUT"

  if is_port_in_use "$LISTEN_PORT"; then
    log_warn "检测到 TCP 端口 ${LISTEN_PORT} 已被占用："
    show_port_owner "$LISTEN_PORT"

    if [[ "$AUTO_PORT" == "1" || ! ( -r /dev/tty && -w /dev/tty ) ]]; then
      LISTEN_PORT="$(pick_random_port)"
      log_info "已自动切换为未占用的随机高位端口: ${LISTEN_PORT}"
      return 0
    fi

    while true; do
      local user_port=""
      printf "直接按回车自动使用随机高位端口 (10000-60000)，或输入自定义端口 [30秒无输入将自动随机]: " >/dev/tty
      read -r -t 30 user_port </dev/tty || true
      echo "" >/dev/tty

      if [[ -z "$user_port" ]]; then
        LISTEN_PORT="$(pick_random_port)"
        log_info "已选择随机高位端口: ${LISTEN_PORT}"
        break
      fi

      if ! is_valid_port "$user_port"; then
        log_warn "端口格式不对，请输入 1-65535 之间的数字。"
        continue
      fi
      if is_port_in_use "$user_port"; then
        log_warn "端口 ${user_port} 同样已被占用，请换一个。"
        continue
      fi

      LISTEN_PORT="$user_port"
      log_ok "已确认使用自定义端口: ${LISTEN_PORT}"
      break
    done
  else
    log_ok "TCP 端口 ${LISTEN_PORT} 空闲可用。"
  fi
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    armv7l)        echo "armv7" ;;
    *)
      log_error "暂不支持的 CPU 架构: $(uname -m)"
      exit 1
      ;;
  esac
}

resolve_latest_version() {
  if [[ -n "$SING_BOX_VERSION" ]]; then
    echo "$SING_BOX_VERSION"
    return 0
  fi

  local effective_url ver=""
  effective_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' --max-time 15 "https://github.com/SagerNet/sing-box/releases/latest" 2>/dev/null || true)"
  if [[ "$effective_url" =~ /releases/tag/v?([0-9]+\.[0-9]+\.[0-9]+[^/[:space:]]*) ]]; then
    ver="${BASH_REMATCH[1]}"
  fi

  if [[ -z "$ver" ]]; then
    ver="$(curl -fsSL --max-time 15 "https://api.github.com/repos/SagerNet/sing-box/releases/latest" | jq -r '.tag_name // empty' | sed 's/^v//')"
  fi

  if [[ -z "$ver" ]]; then
    log_error "无法获取 sing-box 最新版本号，请检查服务器访问 GitHub 是否通畅，或使用 --version 指定版本。"
    exit 1
  fi
  echo "$ver"
}

install_sing_box() {
  local arch ver url tmp_dir tarball
  arch="$(detect_arch)"
  ver="$(resolve_latest_version)"
  INSTALLED_VERSION="$ver"
  url="https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${arch}.tar.gz"

  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' EXIT

  tarball="${tmp_dir}/sing-box.tar.gz"
  log_info "正在下载官方 sing-box v${ver} (linux-${arch})..."
  curl -fL --retry 3 --connect-timeout 15 --max-time 180 -o "$tarball" "$url"

  tar -xzf "$tarball" -C "$tmp_dir"
  local extracted_bin="${tmp_dir}/sing-box-${ver}-linux-${arch}/sing-box"
  if [[ ! -f "$extracted_bin" ]]; then
    extracted_bin="$(find "$tmp_dir" -maxdepth 3 -type f -name 'sing-box' | head -n 1)"
  fi
  if [[ ! -f "$extracted_bin" ]]; then
    log_error "解压后未找到 sing-box 二进制文件。"
    exit 1
  fi

  if systemctl is-active --quiet sing-box 2>/dev/null; then
    systemctl stop sing-box
  fi

  install -m 0755 "$extracted_bin" "$BIN_PATH"
  rm -rf "$tmp_dir"
  trap - EXIT
  log_ok "已安装 sing-box: $("$BIN_PATH" version | head -n 1)"
}

generate_credentials() {
  log_info "正在自动生成 UUID、Reality 密钥对与 ShortId..."
  UUID="$("$BIN_PATH" generate uuid | tr -d '[:space:]')"

  local keypair
  keypair="$("$BIN_PATH" generate reality-keypair)"
  PRIVATE_KEY="$(printf '%s\n' "$keypair" | awk -F': ' '/PrivateKey/{print $2}' | tr -d '[:space:]')"
  PUBLIC_KEY="$(printf '%s\n' "$keypair" | awk -F': ' '/PublicKey/{print $2}' | tr -d '[:space:]')"
  SHORT_ID="$(openssl rand -hex 4)"

  if [[ -z "$UUID" || -z "$PRIVATE_KEY" || -z "$PUBLIC_KEY" || -z "$SHORT_ID" ]]; then
    log_error "凭证生成失败，请检查 sing-box 与 openssl 输出。"
    exit 1
  fi
  log_ok "凭证生成完成。"
}

detect_listen_addr() {
  if [[ -f /proc/net/if_inet6 ]] \
    && [[ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 1)" == "0" ]] \
    && [[ "$(cat /proc/sys/net/ipv6/bindv6only 2>/dev/null || echo 0)" == "0" ]]; then
    echo "::"
  else
    echo "0.0.0.0"
  fi
}

write_config() {
  mkdir -p "$CONF_DIR"
  chmod 700 "$CONF_DIR"

  local listen_addr
  listen_addr="$(detect_listen_addr)"

  jq -n \
    --arg listen "$listen_addr" \
    --argjson listen_port "$LISTEN_PORT" \
    --arg uuid "$UUID" \
    --arg sni_host "$SNI_HOST" \
    --argjson sni_port "$SNI_PORT" \
    --arg private_key "$PRIVATE_KEY" \
    --arg short_id "$SHORT_ID" \
    '{
      log: {
        level: "warn",
        timestamp: true
      },
      inbounds: [
        {
          type: "vless",
          tag: "vless-in",
          listen: $listen,
          listen_port: $listen_port,
          users: [
            {
              uuid: $uuid,
              flow: "xtls-rprx-vision"
            }
          ],
          tls: {
            enabled: true,
            server_name: $sni_host,
            reality: {
              enabled: true,
              handshake: {
                server: $sni_host,
                server_port: $sni_port
              },
              private_key: $private_key,
              short_id: [$short_id]
            }
          }
        }
      ],
      outbounds: [
        {
          type: "direct",
          tag: "direct"
        }
      ],
      route: {
        rules: [
          {
            action: "sniff"
          }
        ],
        final: "direct"
      }
    }' > "$CONF_FILE"

  chmod 600 "$CONF_FILE"

  log_info "正在校验 ${CONF_FILE} 语法..."
  "$BIN_PATH" check -c "$CONF_FILE"
  log_ok "配置语法校验通过。"
}

enable_bbr() {
  local current_cc
  current_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
  if [[ "$current_cc" == "bbr" ]]; then
    BBR_STATUS="已开启 (bbr)"
    log_ok "TCP BBR 已处于开启状态。"
    return 0
  fi

  modprobe tcp_bbr 2>/dev/null || true
  if grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    cat > "$BBR_SYSCTL_FILE" <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
    sysctl -p "$BBR_SYSCTL_FILE" >/dev/null 2>&1 || true
    current_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
    if [[ "$current_cc" == "bbr" ]]; then
      BBR_STATUS="已开启 (bbr)"
      log_ok "已成功开启 Linux 内核 TCP BBR。"
    else
      BBR_STATUS="尝试开启失败 (当前: ${current_cc})"
      log_warn "写入 BBR 配置后仍为 ${current_cc}，可能是虚拟化环境限制。"
    fi
  else
    BBR_STATUS="内核不支持 (当前: ${current_cc})"
    log_warn "当前内核不支持 tcp_bbr 模块，跳过 BBR 开启。"
  fi
}

setup_systemd() {
  log_info "配置 systemd 守护进程与开机自启..."
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=sing-box VLESS Reality Service
Documentation=https://sing-box.sagernet.org
After=network.target nss-lookup.target network-online.target

[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
ExecStart=${BIN_PATH} run -c ${CONF_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=5s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable sing-box >/dev/null 2>&1
  systemctl restart sing-box
  sleep 1

  if ! systemctl is-active --quiet sing-box; then
    log_error "sing-box 启动失败，最近日志如下："
    journalctl -u sing-box -n 20 --no-pager >&2 || true
    exit 1
  fi
  log_ok "sing-box 服务已启动并设为开机自启。"
}

configure_firewall() {
  FW_TYPE="none"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    ufw allow "${LISTEN_PORT}/tcp" comment "sing-box-reality" >/dev/null
    FW_TYPE="ufw"
    log_ok "已在 UFW 防火墙放行 TCP ${LISTEN_PORT}（未改动其他现有规则）。"
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    firewall-cmd --permanent --add-port="${LISTEN_PORT}/tcp" >/dev/null
    firewall-cmd --reload >/dev/null
    FW_TYPE="firewalld"
    log_ok "已在 firewalld 防火墙放行 TCP ${LISTEN_PORT}。"
  else
    log_warn "未检测到启用中的 ufw / firewalld；如有云厂商安全组，请确认已放行 TCP ${LISTEN_PORT}。"
  fi
}

save_meta() {
  cat > "$META_FILE" <<EOF
LISTEN_PORT=${LISTEN_PORT}
SNI_HOST=${SNI_HOST}
SNI_PORT=${SNI_PORT}
FW_TYPE=${FW_TYPE}
EOF
  chmod 600 "$META_FILE"
}

detect_public_ip() {
  local ip=""
  for url in "https://api.ipify.org" "https://ifconfig.me" "https://icanhazip.com"; do
    ip="$(curl -4 -fsSL --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "$ip"
      return 0
    fi
  done
  for url in "https://api64.ipify.org" "https://icanhazip.com"; do
    ip="$(curl -6 -fsSL --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return 0
    fi
  done
  echo "YOUR_SERVER_IP"
}

print_result() {
  local server_ip connect_host remark encoded_remark vless_uri yaml_remark
  server_ip="$(detect_public_ip)"
  if [[ "$server_ip" == *:* ]]; then
    connect_host="[${server_ip}]"
  else
    connect_host="$server_ip"
  fi

  remark="${NODE_NAME:-Reality-${server_ip}}"
  encoded_remark="$(jq -rn --arg v "$remark" '$v|@uri')"
  yaml_remark="${remark//\"/\\\"}"

  vless_uri="vless://${UUID}@${connect_host}:${LISTEN_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI_HOST}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#${encoded_remark}"

  echo ""
  echo -e "${GREEN}================================================================${NC}"
  echo -e "${GREEN}  sing-box (VLESS + Reality + Vision) 部署完成！${NC}"
  echo -e "${GREEN}================================================================${NC}"
  echo -e "  sing-box 版本 : v${INSTALLED_VERSION}"
  echo -e "  TCP BBR 状态  : ${BBR_STATUS}"
  echo -e "  防火墙放行    : ${FW_TYPE} (TCP ${LISTEN_PORT})"
  echo -e "----------------------------------------------------------------"
  echo -e "  服务器 IP     : ${CYAN}${server_ip}${NC}"
  echo -e "  端口 (Port)   : ${CYAN}${LISTEN_PORT}${NC}"
  echo -e "  UUID          : ${CYAN}${UUID}${NC}"
  echo -e "  PublicKey     : ${CYAN}${PUBLIC_KEY}${NC}"
  echo -e "  ShortId       : ${CYAN}${SHORT_ID}${NC}"
  echo -e "  伪装域名 SNI  : ${CYAN}${SNI_HOST}${NC} (握手端口 ${SNI_PORT})"
  echo -e "  流控 / 指纹   : xtls-rprx-vision / chrome (纯 TCP)"
  echo -e "----------------------------------------------------------------"
  echo -e "  ${YELLOW}VLESS 分享链接（兼容 v2rayN / v2rayNG / Shadowrocket / Clash Verge Rev）：${NC}"
  echo ""
  echo "${vless_uri}"
  echo ""
  echo -e "  ${YELLOW}Clash Party / Mihomo YAML 节点片段（可直接贴入本地 YAML 的 proxies 下，无需第三方转换）：${NC}"
  echo ""
  cat <<EOF
  - name: "${yaml_remark}"
    type: vless
    server: ${server_ip}
    port: ${LISTEN_PORT}
    uuid: ${UUID}
    network: tcp
    tls: true
    udp: true
    flow: xtls-rprx-vision
    servername: ${SNI_HOST}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: "${SHORT_ID}"
EOF
  echo ""

  if command -v qrencode >/dev/null 2>&1; then
    echo -e "  ${YELLOW}手机客户端扫码导入：${NC}"
    qrencode -t ANSIUTF8 -m 2 "${vless_uri}"
  else
    log_warn "系统未安装 qrencode，跳过终端二维码显示，请直接复制上方 vless:// 链接。"
  fi
  echo -e "${GREEN}================================================================${NC}"
}

uninstall_all() {
  require_root
  log_info "开始彻底卸载 sing-box 及相关配置..."

  local saved_port=""
  if [[ -f "$META_FILE" ]]; then
    saved_port="$(awk -F= '/^LISTEN_PORT=/{print $2}' "$META_FILE" | tr -d '[:space:]')"
  elif [[ -f "$CONF_FILE" ]] && command -v jq >/dev/null 2>&1; then
    saved_port="$(jq -r '.inbounds[0].listen_port // empty' "$CONF_FILE" 2>/dev/null || true)"
  fi

  systemctl stop sing-box 2>/dev/null || true
  systemctl disable sing-box 2>/dev/null || true
  rm -f "$SERVICE_FILE"
  systemctl daemon-reload 2>/dev/null || true

  if [[ -n "$saved_port" ]] && is_valid_port "$saved_port"; then
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
      ufw delete allow "${saved_port}/tcp" >/dev/null 2>&1 || true
      log_ok "已从 UFW 移除 TCP ${saved_port} 放行规则（未影响其他规则）。"
    elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
      firewall-cmd --permanent --remove-port="${saved_port}/tcp" >/dev/null 2>&1 || true
      firewall-cmd --reload >/dev/null 2>&1 || true
      log_ok "已从 firewalld 移除 TCP ${saved_port} 放行规则。"
    fi
  fi

  rm -rf "$BIN_PATH" "$CONF_DIR" "$BBR_SYSCTL_FILE"
  log_ok "卸载清理完成：已停止服务并删除二进制、配置文件与独立 BBR 配置。"
}

main() {
  parse_args "$@"
  require_root

  if [[ "$ACTION" == "uninstall" ]]; then
    uninstall_all
    exit 0
  fi

  parse_sni
  install_dependencies
  select_listen_port
  install_sing_box
  generate_credentials
  write_config
  enable_bbr
  setup_systemd
  configure_firewall
  save_meta
  print_result
}

main "$@"
