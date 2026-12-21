#!/usr/bin/env bash
# XPK Linux installer (xpk.sh companion)
# Usage:
#   bash install.sh                 # download the latest xpk + xpk.sh from GitHub
#   bash install.sh --local         # install from the current checkout / directory
#   bash install.sh --force         # overwrite an existing installation
#   bash install.sh --proxy URL     # use a proxy for downloads

set -euo pipefail

REPO="${XPK_REPO:-nalan033/xpk}"
BRANCH="${XPK_BRANCH:-main}"
RAW_BASE="${XPK_RAW_BASE:-https://raw.githubusercontent.com/${REPO}/${BRANCH}}"

XPK_DIR="${XPK_DIR:-/etc/xpk}"
XPK_BIN="${XPK_DIR}/bin/xpk"
XPK_SH="${XPK_DIR}/sh/xpk.sh"
XPK_CONF_DIR="${XPK_DIR}/conf"
XPK_LOG_DIR="${XPK_LOG_DIR:-/var/log/xpk}"
XPK_STATE_DIR="${XPK_STATE_DIR:-/var/lib/xpk}"
XPK_CMD="/usr/local/bin/xpk"
XPK_UNIT="/etc/systemd/system/xpk.service"
XPK_ENV="${XPK_DIR}/xpk.env"
XPK_INSTALLER="${XPK_DIR}/install.sh"

FORCE=0
LOCAL=0
PROXY_URL="${XPK_PROXY:-}"
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
else
    SCRIPT_DIR=""
fi

green=$'\e[32m'; yellow=$'\e[33m'; red=$'\e[31m'; cyan=$'\e[36m'; bold=$'\e[1m'; reset=$'\e[0m'
say()  { printf '%s\n' "$*"; }
ok()   { printf '%s✔%s %s\n' "$green" "$reset" "$*"; }
warn() { printf '%s!%s %s\n' "$yellow" "$reset" "$*" >&2; }
die()  { printf '%s✘%s %s\n' "$red" "$reset" "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
XPK Linux 一键安装脚本

用法:
  bash install.sh                 在线安装最新 xpk 与管理脚本
  bash install.sh --local         使用当前目录中的 xpk / xpk.sh 安装（本地仓库/离线）
  bash install.sh --force         覆盖已安装版本（相当于重装）
  bash install.sh --proxy URL     通过指定代理下载，如 -p http://127.0.0.1:7890
  bash install.sh --help          显示本帮助

安装后:
  xpk help                        查看管理命令
  xpk status                      查看服务状态
  xpk update all                  更新内核和管理脚本
  xpk uninstall                   卸载 xpk

默认路径:
  内核       /etc/xpk/bin/xpk
  管理脚本   /usr/local/bin/xpk -> /etc/xpk/sh/xpk.sh
  配置目录   /etc/xpk/conf
  日志目录   /var/log/xpk
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -l|--local) LOCAL=1; shift ;;
        -f|--force) FORCE=1; shift ;;
        -p|--proxy)
            [ $# -ge 2 ] || die "($1) 缺少代理地址，例如: $1 http://127.0.0.1:7890"
            PROXY_URL="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1（使用 --help 查看帮助）" ;;
    esac
done

[ "$(id -u)" = "0" ] || die "请使用 root 运行安装脚本（sudo bash install.sh）"
[ "$(uname -s)" = "Linux" ] || die "此脚本仅支持 Linux"
case "$(uname -m)" in
    x86_64|amd64) ;;
    *) die "当前 GitHub 仓库仅提供 Linux x86-64 的 xpk；你的架构是 $(uname -m)" ;;
esac
command -v install >/dev/null 2>&1 || die "缺少 install 命令（coreutils）"
if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    die "缺少 curl 或 wget，请先安装其中一个（如 apt-get update && apt-get install -y curl ca-certificates）"
fi
[ -n "$PROXY_URL" ] && export https_proxy="$PROXY_URL" http_proxy="$PROXY_URL"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/xpk-install.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

download() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 20 -o "$out" "$url"
    else
        wget -O "$out" "$url"
    fi
}

say "${bold}XPK Linux 安装${reset}"
say "仓库: https://github.com/${REPO}"

if [ "$LOCAL" = 1 ]; then
    [ -n "$SCRIPT_DIR" ] || die "--local 需要从本地 install.sh 文件运行"
    CORE_SRC="${SCRIPT_DIR}/xpk"
    SH_SRC="${SCRIPT_DIR}/xpk.sh"
    INSTALLER_SRC="${SCRIPT_DIR}/install.sh"
    [ -f "$CORE_SRC" ] || die "--local: 找不到 ${CORE_SRC}"
    [ -f "$SH_SRC" ] || die "--local: 找不到 ${SH_SRC}"
    say "模式: 本地文件 (${SCRIPT_DIR})"
else
    CORE_SRC="${TMP_DIR}/xpk"
    SH_SRC="${TMP_DIR}/xpk.sh"
    say "下载内核: ${RAW_BASE}/xpk"
    download "${RAW_BASE}/xpk" "$CORE_SRC" || die "下载 xpk 内核失败"
    say "下载管理脚本: ${RAW_BASE}/xpk.sh"
    download "${RAW_BASE}/xpk.sh" "$SH_SRC" || die "下载 xpk.sh 失败"
    INSTALLER_SRC="${TMP_DIR}/install.sh"
    download "${RAW_BASE}/install.sh" "$INSTALLER_SRC" 2>/dev/null || { rm -f "$INSTALLER_SRC"; INSTALLER_SRC=""; }
fi

chmod +x "$CORE_SRC"
"$CORE_SRC" version >/dev/null 2>&1 || die "下载的 xpk 无法运行（不是有效的 Linux x86-64 二进制）"
if ! bash -n "$SH_SRC" 2>/dev/null; then
    die "下载的 xpk.sh 语法检查失败"
fi

if [ -e "$XPK_BIN" ] && [ "$FORCE" != 1 ]; then
    die "检测到已安装 xpk。重装请加 --force，或使用: xpk update all"
fi

# Stop an existing installation before replacing files.
if [ -e "$XPK_BIN" ]; then
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl stop xpk.service >/dev/null 2>&1 || true
    elif [ -f "${XPK_STATE_DIR}/xpk.pid" ]; then
        old_pid="$(cat "${XPK_STATE_DIR}/xpk.pid" 2>/dev/null || true)"
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill "$old_pid" 2>/dev/null || true
        fi
    fi
fi

install -d -m 0755 "$XPK_DIR" "${XPK_DIR}/bin" "${XPK_DIR}/sh" "$XPK_LOG_DIR" "$XPK_STATE_DIR"
install -d -m 0700 "$XPK_CONF_DIR"
install -m 0755 "$CORE_SRC" "$XPK_BIN"
install -m 0755 "$SH_SRC" "$XPK_SH"
if [ -n "${INSTALLER_SRC:-}" ] && [ -f "$INSTALLER_SRC" ] && [ "$INSTALLER_SRC" != "$XPK_INSTALLER" ]; then
    install -m 0755 "$INSTALLER_SRC" "$XPK_INSTALLER"
fi
install -d -m 0755 /usr/local/bin
ln -sfn "$XPK_SH" "$XPK_CMD"
chmod 0755 "$XPK_SH" "$XPK_BIN"

if [ ! -f "$XPK_ENV" ]; then
    cat >"$XPK_ENV" <<'EOF'
# xpk.sh control port (127.0.0.1 only)
XPK_CONTROL_PORT=19090
EOF
    chmod 0600 "$XPK_ENV"
fi

if [ ! -f "${XPK_CONF_DIR}/direct.toml" ] && ! compgen -G "${XPK_CONF_DIR}/*.toml" >/dev/null; then
    cat >"${XPK_CONF_DIR}/direct.toml" <<'EOF'
# 默认直连配置：仅提供本机 SOCKS5 入站，可用于验证安装
version = 2
state_file = "state.txt"

[log]
level = "info"
console = false
output = "/var/log/xpk/current.log"

[[inbounds]]
tag = "socks-in"
type = "socks5"
listen = "127.0.0.1"
port = 1080
udp = true
sniff = true

[[outbounds]]
tag = "direct"
type = "direct"

[route]
final = "direct"
udp_final = "direct"
EOF
    chmod 0600 "${XPK_CONF_DIR}/direct.toml"
fi

# Ensure there is an active config (symlink + name marker).
if [ ! -f "${XPK_DIR}/active" ] || [ ! -e "${XPK_CONF_DIR}/active.toml" ]; then
    first_conf=""
    for f in "$XPK_CONF_DIR"/*.toml; do
        [ -e "$f" ] || continue
        b="$(basename "$f")"
        [ "$b" = "active.toml" ] && continue
        first_conf="$b"
        break
    done
    if [ -n "$first_conf" ]; then
        name="${first_conf%.toml}"
        printf '%s\n' "$name" > "${XPK_DIR}/active"
        ln -sfn "$first_conf" "${XPK_CONF_DIR}/active.toml"
        chmod 0600 "${XPK_DIR}/active"
    fi
fi

cat >"$XPK_UNIT" <<'EOF'
[Unit]
Description=XPK proxy kernel
Documentation=https://github.com/nalan033/xpk
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=-/etc/xpk/xpk.env
ExecStart=/etc/xpk/bin/xpk run -c /etc/xpk/conf/active.toml --control ${XPK_CONTROL_PORT}
WorkingDirectory=/etc/xpk/conf
Restart=on-failure
RestartSec=3
LimitNOFILE=65535
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl daemon-reload
    systemctl enable xpk.service >/dev/null 2>&1 || true
    "$XPK_CMD" start || die "xpk 服务启动失败，请查看: systemctl status xpk.service"
    say "服务管理: systemd (xpk.service)"
else
    warn "没有可用的 systemd，将使用后台进程模式（nohup + PID 文件）。"
    "$XPK_CMD" start || die "xpk 后台进程启动失败，请查看: ${XPK_LOG_DIR}/console.log"
    say "服务管理: 后台进程（${XPK_STATE_DIR}/xpk.pid）"
fi

say ""
ok "XPK 安装完成"
say "  内核:       ${XPK_BIN} ($("$XPK_BIN" version 2>/dev/null | head -n 1))"
say "  当前配置:   $(cat "${XPK_DIR}/active" 2>/dev/null || echo '（无）')"
say "  配置目录:   ${XPK_CONF_DIR}"
say "  管理命令:   xpk help"
say "  查看状态:   xpk status"
say "  添加节点:   xpk add <名称> <协议> <服务器> <端口> [密码] [SNI]"
say "  查看日志:   xpk log"
