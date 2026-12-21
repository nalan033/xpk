#!/usr/bin/env bash
# xpk.sh - Linux service / config manager for XPK (XPkernel)
# Modeled after the everyday "one-line install + command manager" workflow
# of 233boy/sing-box, tailored for nalan033/xpk.
#
# Install:
#   bash install.sh
# Then:
#   xpk help

set -euo pipefail

XPK_VERSION="1.0.0"
REPO="${XPK_REPO:-nalan033/xpk}"
BRANCH="${XPK_BRANCH:-main}"
RAW_BASE="${XPK_RAW_BASE:-https://raw.githubusercontent.com/${REPO}/${BRANCH}}"

XPK_DIR="/etc/xpk"
XPK_BIN="${XPK_DIR}/bin/xpk"
XPK_DIR_CONF="${XPK_DIR}/conf"
XPK_ACTIVE_NAME="${XPK_DIR}/active"
XPK_ACTIVE_CONF="${XPK_DIR_CONF}/active.toml"
XPK_ENV="${XPK_DIR}/xpk.env"
XPK_LOG_DIR="/var/log/xpk"
XPK_STATE_DIR="/var/lib/xpk"
XPK_PID_FILE="${XPK_STATE_DIR}/xpk.pid"
XPK_CONSOLE_LOG="${XPK_LOG_DIR}/console.log"
XPK_UNIT="/etc/systemd/system/xpk.service"
XPK_INSTALLER="${XPK_DIR}/install.sh"
XPK_CMD="/usr/local/bin/xpk"

if [ -t 1 ]; then
    c_red=$'\e[31m'; c_green=$'\e[32m'; c_yellow=$'\e[33m'; c_cyan=$'\e[36m'
    c_bold=$'\e[1m'; c_reset=$'\e[0m'
else
    c_red=''; c_green=''; c_yellow=''; c_cyan=''; c_bold=''; c_reset=''
fi
ok()   { printf '%s✔%s %s\n' "$c_green" "$c_reset" "$*"; }
info() { printf '%s•%s %s\n' "$c_cyan" "$c_reset" "$*"; }
warn() { printf '%s!%s %s\n' "$c_yellow" "$c_reset" "$*" >&2; }
die()  { printf '%s✘%s %s\n' "$c_red" "$c_reset" "$*" >&2; exit 1; }

load_env() {
    if [ -f "$XPK_ENV" ]; then
        # shellcheck disable=SC1090
        . "$XPK_ENV"
    fi
    XPK_CONTROL_PORT="${XPK_CONTROL_PORT:-19090}"
    case "$XPK_CONTROL_PORT" in ''|*[!0-9]*) die "无效的控制端口: $XPK_CONTROL_PORT" ;; esac
}

require_root() {
    [ "$(id -u)" = "0" ] || die "请使用 root 运行（sudo xpk $*）"
}

require_installed() {
    [ -x "$XPK_BIN" ] || die "未找到 ${XPK_BIN}，请先运行 install.sh 安装"
}

have_systemd() {
    [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 && [ -f "$XPK_UNIT" ]
}

active_name() {
    if [ -f "$XPK_ACTIVE_NAME" ]; then
        head -n 1 "$XPK_ACTIVE_NAME" 2>/dev/null || true
    fi
}

active_conf() {
    [ -e "$XPK_ACTIVE_CONF" ] || return 1
    printf '%s\n' "$XPK_ACTIVE_CONF"
}

conf_path() {
    local name="$1"
    printf '%s/%s.toml\n' "$XPK_DIR_CONF" "$name"
}

valid_name() {
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]
}

service_pid() {
    if have_systemd; then
        systemctl show -p MainPID --value xpk.service 2>/dev/null || true
    elif [ -f "$XPK_PID_FILE" ]; then
        cat "$XPK_PID_FILE" 2>/dev/null || true
    fi
}

is_running() {
    if have_systemd; then
        systemctl is-active --quiet xpk.service 2>/dev/null
        return $?
    fi
    local pid
    pid="$(service_pid)"
    [ -n "$pid" ] && [ "$pid" != "0" ] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    [ -r "/proc/$pid/cmdline" ] || return 0
    tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q 'xpk'
}

active_log_path() {
    local path=""
    if [ -r "$XPK_ACTIVE_CONF" ]; then
        path="$(awk -F'"' '/^[[:space:]]*output[[:space:]]*=/{print $2; exit}' "$XPK_ACTIVE_CONF" 2>/dev/null || true)"
    fi
    if [ -n "$path" ]; then
        case "$path" in
            /*) printf '%s\n' "$path" ;;
            *) printf '%s/%s\n' "$XPK_DIR_CONF" "$path" ;;
        esac
    elif [ -f "$XPK_LOG_DIR/current.log" ]; then
        printf '%s\n' "$XPK_LOG_DIR/current.log"
    else
        printf '%s\n' "$XPK_CONSOLE_LOG"
    fi
}

download_to() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 20 -o "$out" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$out" "$url"
    else
        die "缺少 curl 或 wget，无法下载"
    fi
}

api_request() {
    local method="$1" path="$2" timeout="${3:-20}"
    local base="http://127.0.0.1:${XPK_CONTROL_PORT}"
    if command -v curl >/dev/null 2>&1; then
        curl -sS --max-time "$timeout" -X "$method" "${base}${path}"
    elif command -v wget >/dev/null 2>&1; then
        if [ "$method" = "GET" ]; then
            wget -qO- --timeout="$timeout" "${base}${path}"
        else
            wget -qO- --timeout="$timeout" --method="$method" --body-data='' "${base}${path}"
        fi
    else
        die "缺少 curl 或 wget"
    fi
}

pretty_json() {
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), ensure_ascii=False, indent=2))' 2>/dev/null || cat
    else
        cat
    fi
}

urlencode() {
    local LC_ALL=C
    local s="$1" out="" c i hex
    for ((i = 0; i < ${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            [a-zA-Z0-9.~_-]) out+="$c" ;;
            *) printf -v hex '%%%02X' "'$c"; out+="$hex" ;;
        esac
    done
    printf '%s' "$out"
}

toml_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

show_help() {
    cat <<'EOF'
xpk script v1.0.0（适用于 nalan033/xpk 的 Linux 管理脚本）
Usage: xpk <command> [args...]
       xpk                        无参数进入交互菜单（同 xpk menu）

基本:
  help, h                    显示本帮助
  menu, main                 进入交互菜单
  version, v                 显示脚本 / 内核版本
  status, s                  服务状态、当前配置、控制 API 状态
  list, ls                   列出所有配置（* 为当前配置）
  show [name]                输出配置 TOML（默认当前配置）

配置:
  add [protocol] [port]       添加本机服务端入站：自动生成协议-端口名、随机密码、
                             监听 [::]（IPv4+IPv6），并显示客户端配置
                             支持 anytls / anytls+ws / anytls+wss / socks5 / http / https
                             不带参数时进入交互式协议/端口向导
  add-client ...              旧版客户端出站配置（连接远程服务器的本地 SOCKS5 模式）
  use <name>                 切换当前配置（运行中会自动重启）
  check [name|all]           用 xpk check 校验配置
  del <name> [-y]            删除配置（删除当前配置会切换到下一个）

启动与更新:
  start                      启动 xpk 服务
  stop                       停止 xpk 服务
  restart                    重启 xpk 服务
  reinstall                  重新运行安装脚本（覆盖安装）
  update [core|sh|all]       从 GitHub 更新内核 / 脚本（默认 all）
  uninstall [-y]             卸载 xpk、服务和全部配置
  log [-f] [行数]            查看当前配置日志（-f 持续跟踪）
  port [端口]                查看或设置控制接口端口（默认 19090）

节点 / API:
  groups, g                  查看运行中的策略组（GET /groups）
  switch <组> <成员>          切换 select 策略组成员（POST /group/select）
  reload                     热重载当前配置（POST /reload）
  api [GET|POST] <path>      直接请求本地控制接口，如: xpk api GET /status
  bin [args...]              直接调用 /etc/xpk/bin/xpk
  latency [name] [参数...]   延迟测试（默认 --all）
                             例: xpk latency --group Proxy
                                 xpk latency demo --node "香港 01"

配置添加示例:
  xpk add anytls 61234          # 生成 anytls-61234.toml，监听 [::]:61234
  xpk add anytls+ws            # 交互式输入端口（默认随机空闲端口）
  xpk add anytls+wss 443
  xpk add socks5               # SOCKS5 服务端入站，自动生成用户名/密码
  xpk add http 8080
  xpk add https 8443
  xpk add-client hk anytls 203.0.113.10 443 'password' --sni example.com

路径:
  配置目录 /etc/xpk/conf （当前配置 active.toml -> <name>.toml）
  日志目录 /var/log/xpk
  内核位置 /etc/xpk/bin/xpk
  项目地址 https://github.com/nalan033/xpk
EOF
}

cmd_version() {
    printf 'xpk.sh %s\n' "$XPK_VERSION"
    if [ -x "$XPK_BIN" ]; then
        printf 'core: %s\n' "$("$XPK_BIN" version 2>/dev/null | head -n 1 || true)"
        printf 'path: %s\n' "$XPK_BIN"
    else
        printf 'core: 未安装\n'
    fi
    printf 'repo: https://github.com/%s\n' "$REPO"
}

cmd_status() {
    local name state pid
    name="$(active_name)"
    printf '%sXPK 状态%s\n' "$c_bold" "$c_reset"
    if have_systemd; then
        state="$(systemctl is-active xpk.service 2>/dev/null || true)"
        pid="$(service_pid)"
        printf '  服务:     systemd / %s\n' "${state:-unknown}"
    else
        pid="$(service_pid)"
        if is_running; then state="active"; else state="inactive"; fi
        printf '  服务:     后台进程 / %s\n' "$state"
    fi
    printf '  PID:      %s\n' "${pid:-（无）}"
    printf '  当前配置: %s\n' "${name:-（无）}"
    printf '  内核:     %s\n' "$("$XPK_BIN" version 2>/dev/null | head -n 1 || true)"
    printf '  控制端口: 127.0.0.1:%s\n' "$XPK_CONTROL_PORT"
    if is_running; then
        printf '\n%s控制 API /status%s\n' "$c_bold" "$c_reset"
        api_request GET /status 3 2>/dev/null | pretty_json || true
        printf '\n'
        if command -v ss >/dev/null 2>&1; then
            printf '%s监听端口%s\n' "$c_bold" "$c_reset"
            ss -lntp 2>/dev/null | grep -E 'xpk|pid='"$pid" || true
        fi
    else
        printf '\n  服务未运行。启动: xpk start\n'
    fi
}

cmd_list() {
    local active f name mark count=0
    active="$(active_name)"
    [ -d "$XPK_DIR_CONF" ] || die "配置目录不存在: $XPK_DIR_CONF"
    printf '%-2s %-24s %s\n' '' '名称' '文件'
    for f in "$XPK_DIR_CONF"/*.toml; do
        [ -e "$f" ] || continue
        name="$(basename "$f" .toml)"
        [ "$name" = "active" ] && continue
        mark=" "
        [ "$name" = "$active" ] && mark="*"
        printf '%-2s %-24s %s\n' "$mark" "$name" "$f"
        count=$((count + 1))
    done
    [ "$count" -gt 0 ] || printf '(暂无配置，可使用 xpk add 创建)\n'
    printf '\n* = 当前配置；切换: xpk use <name>\n'
}

cmd_show() {
    local name="${1:-}" file
    if [ -n "$name" ]; then
        valid_name "$name" || die "无效配置名: $name"
        file="$(conf_path "$name")"
    else
        file="$(active_conf)" || die "没有当前配置"
    fi
    [ -f "$file" ] || die "找不到配置: $file"
    cat "$file"
}

cmd_use() {
    local name="${1:-}" file
    [ -n "$name" ] || die "用法: xpk use <name>"
    valid_name "$name" || die "无效配置名: $name"
    file="$(conf_path "$name")"
    [ -f "$file" ] || die "找不到配置: $file"
    local was_running=0
    if is_running; then was_running=1; fi
    if [ "$was_running" = 1 ]; then
        service_stop >/dev/null
    fi
    ln -sfn "${name}.toml" "$XPK_ACTIVE_CONF"
    printf '%s\n' "$name" >"$XPK_ACTIVE_NAME"
    chmod 0600 "$XPK_ACTIVE_NAME"
    ok "已切换当前配置: ${c_bold}${name}${c_reset}"
    if [ "$was_running" = 1 ]; then
        service_start || return $?
    else
        info "服务当前未运行，启动: xpk start"
    fi
}

service_start() {
    require_installed
    load_env
    local conf
    conf="$(active_conf)" || die "没有当前配置，可先: xpk list / xpk add"
    info "校验配置: $(active_name)"
    "$XPK_BIN" check -c "$conf" >/dev/null || die "配置校验失败（运行 xpk check 查看详情）"
    mkdir -p "$XPK_LOG_DIR" "$XPK_STATE_DIR"
    if have_systemd; then
        systemctl enable xpk.service >/dev/null 2>&1 || true
        systemctl start xpk.service
        sleep 1
        if is_running; then
            ok "xpk 已启动 (systemd, PID $(service_pid))"
        else
            journalctl -u xpk.service -n 15 --no-pager 2>/dev/null || true
            die "启动失败，查看: xpk log"
        fi
    else
        if is_running; then info "xpk 已在运行 (PID $(service_pid))"; return 0; fi
        : >>"$XPK_CONSOLE_LOG"
        nohup "$XPK_BIN" run -c "$conf" --control "$XPK_CONTROL_PORT" \
            </dev/null >>"$XPK_CONSOLE_LOG" 2>&1 &
        local pid=$!
        printf '%s\n' "$pid" >"$XPK_PID_FILE"
        sleep 1
        if ! kill -0 "$pid" 2>/dev/null; then
            rm -f "$XPK_PID_FILE"
            tail -n 20 "$XPK_CONSOLE_LOG" 2>/dev/null || true
            die "启动失败，查看: xpk log"
        fi
        ok "xpk 已启动 (后台进程, PID $pid)"
    fi
}

service_stop() {
    if have_systemd; then
        systemctl stop xpk.service 2>/dev/null || true
        if is_running; then die "停止 systemd 服务失败"; fi
        ok "xpk 已停止"
        return 0
    fi
    local pid
    pid="$(service_pid)"
    if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
        rm -f "$XPK_PID_FILE"
        info "xpk 未在运行"
        return 0
    fi
    kill "$pid" 2>/dev/null || true
    local i
    for i in $(seq 1 50); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null || true
        sleep 0.2
    fi
    rm -f "$XPK_PID_FILE"
    ok "xpk 已停止"
}

cmd_start() { service_start; }
cmd_stop() { service_stop; }
cmd_restart() {
    service_stop >/dev/null || true
    service_start
}

cmd_check() {
    load_env
    local target="${1:-}"
    local files=()
    if [ -z "$target" ] || [ "$target" = "active" ]; then
        active_conf >/dev/null || die "没有当前配置"
        files=("$XPK_ACTIVE_CONF")
    elif [ "$target" = "all" ]; then
        local f
        for f in "$XPK_DIR_CONF"/*.toml; do
            [ -e "$f" ] || continue
            [ "$(basename "$f")" = "active.toml" ] && continue
            files+=("$f")
        done
        [ "${#files[@]}" -gt 0 ] || die "没有可检查的配置"
    else
        valid_name "$target" || die "无效配置名: $target"
        files=("$(conf_path "$target")")
        [ -f "${files[0]}" ] || die "找不到配置: ${files[0]}"
    fi
    local failed=0 file
    for file in "${files[@]}"; do
        printf '%s== %s ==%s\n' "$c_bold" "$(basename "$file")" "$c_reset"
        if "$XPK_BIN" check -c "$file"; then :; else failed=1; fi
    done
    return "$failed"
}

cmd_add_client() {
    load_env
    if [ "$#" -eq 0 ]; then
        local input
        read -r -p "配置名称 (字母数字._-): " input || true
        set -- "$input"
    fi
    local name="${1:-}"; shift || true
    [ -n "$name" ] || die "缺少配置名称"
    valid_name "$name" || die "配置名称只能包含字母、数字、下划线、点、连字符，且以字母数字开头"
    local target
    target="$(conf_path "$name")"
    [ ! -e "$target" ] || die "配置已存在: $name（删除: xpk del $name）"

    local proto="" server="" port="" password="" sni="" username="" local_port="1080"
    local ws_host="" path=""
    local no_use=0
    if [ "$#" -ge 3 ]; then
        proto="$1"; server="$2"; port="$3"; shift 3
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --password|-p) [ "$#" -ge 2 ] || die "$1 缺少参数"; password="$2"; shift 2 ;;
                --sni)         [ "$#" -ge 2 ] || die "$1 缺少参数"; sni="$2"; shift 2 ;;
                --username|-u) [ "$#" -ge 2 ] || die "$1 缺少参数"; username="$2"; shift 2 ;;
                --local-port)  [ "$#" -ge 2 ] || die "$1 缺少参数"; local_port="$2"; shift 2 ;;
                --ws-host)     [ "$#" -ge 2 ] || die "$1 缺少参数"; ws_host="$2"; shift 2 ;;
                --path)        [ "$#" -ge 2 ] || die "$1 缺少参数"; path="$2"; shift 2 ;;
                --no-use)      no_use=1; shift ;;
                -*) die "未知选项: $1" ;;
                *)
                    if [ -z "$password" ]; then password="$1";
                    elif [ -z "$sni" ]; then sni="$1";
                    else die "多余参数: $1"; fi
                    shift ;;
            esac
        done
    else
        # Interactive wizard
        read -r -p "协议 anytls/anytls+ws/anytls+wss/socks5/http/https [anytls]: " proto || true
        proto="${proto:-anytls}"
        read -r -p "服务器地址 (IP 或域名): " server || true
        read -r -p "服务器端口: " port || true
        read -r -p "本地 SOCKS5 端口 [1080]: " local_port || true
        local_port="${local_port:-1080}"
        read -r -p "本地监听地址 [127.0.0.1]: " listen || true
        listen="${listen:-127.0.0.1}"
        read -r -p "认证用户名（可空）: " username || true
        if [ "$proto" = "anytls" ] || [ "$proto" = "anytls+ws" ] || [ "$proto" = "anytls+wss" ]; then
            read -r -s -p "AnyTLS 密码: " password; printf '\n'
        else
            read -r -s -p "代理密码（可空）: " password; printf '\n'
        fi
        read -r -p "TLS SNI（AnyTLS/HTTPS，可空则用服务器地址）: " sni || true
        if [ "$proto" = "anytls+ws" ] || [ "$proto" = "anytls+wss" ]; then
            read -r -p "WebSocket Host（可空，默认同 SNI/服务器）: " ws_host || true
            read -r -p "WebSocket 路径 [/xpk]: " path || true
            path="${path:-/xpk}"
        fi
        LISTEN_ADDR_OVERRIDE="${listen:-127.0.0.1}"
    fi

    proto="$(printf '%s' "$proto" | tr '[:upper:]' '[:lower:]')"
    case "$proto" in
        socks|socks5) proto="socks5" ;;
        http) ;;
        https) ;;
        anytls|anytls+ws|anytls+wss) ;;
        *) die "不支持的协议: $proto（可选 anytls / anytls+ws / anytls+wss / socks5 / http / https）" ;;
    esac
    [ -n "$server" ] || die "服务器地址不能为空"
    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "无效服务器端口: $port"
    [[ "$local_port" =~ ^[0-9]+$ ]] && [ "$local_port" -ge 1 ] && [ "$local_port" -le 65535 ] || die "无效本地 SOCKS5 端口: $local_port"
    case "$proto" in
        anytls|anytls+ws|anytls+wss)
            [ -n "$password" ] || die "AnyTLS 需要密码；示例: xpk add $name $proto <server> <port> <password> [--sni SNI]"
            if [ "$proto" != "anytls" ]; then
                path="${path:-/xpk}"
                [[ "$path" = /* ]] || die "WebSocket path 必须以 / 开头，例如 /xpk"
            fi
            ;;
    esac
    local listen="${LISTEN_ADDR_OVERRIDE:-127.0.0.1}"
    if [[ ! "$listen" =~ ^[0-9A-Fa-f:.]+$ ]] && [ "$listen" != "localhost" ]; then
        die "无效本地监听地址: $listen"
    fi

    local esc_server esc_password esc_sni esc_username esc_ws_host esc_path
    esc_server="$(toml_escape "$server")"
    esc_password="$(toml_escape "$password")"
    esc_sni="$(toml_escape "${sni:-$server}")"
    esc_username="$(toml_escape "$username")"
    esc_ws_host="$(toml_escape "$ws_host")"
    esc_path="$(toml_escape "$path")"

    local tmp="${target}.tmp.$$"
    cat >"$tmp" <<EOF
# Generated by xpk.sh $XPK_VERSION
version = 2
state_file = "state.txt"

[log]
level = "info"
console = false
output = "${XPK_LOG_DIR}/current.log"

[[inbounds]]
tag = "socks-in"
type = "socks5"
listen = "${listen}"
port = ${local_port}
udp = true
sniff = true

[[outbounds]]
tag = "proxy"
type = "${proto}"
server = "${esc_server}"
server_port = ${port}
EOF
    case "$proto" in
        anytls|anytls+ws|anytls+wss)
            cat >>"$tmp" <<EOF
password = "${esc_password}"
tls_server_name = "${esc_sni}"
EOF
            if [ "$proto" = "anytls+ws" ] || [ "$proto" = "anytls+wss" ]; then
                if [ -n "$ws_host" ]; then printf 'ws_host = "%s"\n' "$esc_ws_host" >>"$tmp"; fi
                printf 'path = "%s"\n' "$esc_path" >>"$tmp"
            fi
            ;;
        https)
            cat >>"$tmp" <<EOF
tls_server_name = "${esc_sni}"
EOF
            if [ -n "$username" ]; then printf 'username = "%s"\n' "$esc_username" >>"$tmp"; fi
            if [ -n "$password" ]; then printf 'password = "%s"\n' "$esc_password" >>"$tmp"; fi
            ;;
        socks5|http)
            if [ -n "$username" ]; then printf 'username = "%s"\n' "$esc_username" >>"$tmp"; fi
            if [ -n "$password" ]; then printf 'password = "%s"\n' "$esc_password" >>"$tmp"; fi
            ;;
    esac
    local udp_final="direct"
    case "$proto" in anytls|anytls+ws|anytls+wss|socks5) udp_final="Proxy" ;; esac
    cat >>"$tmp" <<EOF

[[outbounds]]
tag = "direct"
type = "direct"

[[outbound_groups]]
tag = "Proxy"
type = "select"
members = ["proxy", "direct"]
select = "proxy"

[route]
final = "Proxy"
udp_final = "${udp_final}"
EOF
    chmod 0600 "$tmp"
    printf '%s\n' "校验生成的配置..."
    if ! "$XPK_BIN" check -c "$tmp"; then
        rm -f "$tmp"
        die "生成的配置未通过 xpk check，请检查参数"
    fi
    mv -f "$tmp" "$target"
    chmod 0600 "$target"
    ok "已创建配置: ${target}"
    printf '  本地 SOCKS5: %s:%s\n' "$listen" "$local_port"
    printf '  节点:        %s (%s, %s:%s)\n' "proxy" "$proto" "$server" "$port"
    if [ "$no_use" = 0 ]; then
        if is_running; then
            cmd_use "$name"
        else
            ln -sfn "${name}.toml" "$XPK_ACTIVE_CONF"
            printf '%s\n' "$name" >"$XPK_ACTIVE_NAME"
            chmod 0600 "$XPK_ACTIVE_NAME"
            info "已设为当前配置；启动: xpk start"
        fi
    else
        info "未切换当前配置；使用: xpk use $name"
    fi
}

pick_free_port() {
    local p i
    for i in $(seq 1 40); do
        p=$((RANDOM % 40001 + 20000))
        if command -v ss >/dev/null 2>&1; then
            if ss -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${p}$"; then
                continue
            fi
        fi
        printf '%s\n' "$p"
        return 0
    done
    printf '%s\n' "$((RANDOM % 40001 + 20000))"
}

random_secret() {
    if [ -r /proc/sys/kernel/random/uuid ]; then
        head -n 1 /proc/sys/kernel/random/uuid
    elif command -v uuidgen >/dev/null 2>&1; then
        uuidgen
    else
        date +%s%N | sha256sum | cut -c1-32
    fi
}

detect_public_ip() {
    local fam="$1" ip=""
    if command -v curl >/dev/null 2>&1; then
        ip="$(curl "-${fam}" -fsS --max-time 5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' | head -n 1 || true)"
        if [ -z "$ip" ] && [ "$fam" = "4" ]; then
            ip="$(curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
        fi
    fi
    if [ -z "$ip" ] && command -v wget >/dev/null 2>&1; then
        ip="$(wget "-${fam}" -qO- --timeout=5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' | head -n 1 || true)"
    fi
    printf '%s' "$ip"
}

print_client_config() {
    local name="$1" proto="$2" port="$3" password="$4" username="$5" path="$6" ipv4="$7" ipv6="$8"
    local addr family esc_addr host b64 n
    echo
    printf '%s-------------- %s --------------%s\n' "$c_bold" "$name" "$c_reset"
    printf '协议 (protocol)         = %s\n' "$proto"
    printf '监听 (listen)           = [::]:%s  (IPv4 + IPv6)\n' "$port"
    case "$proto" in
        anytls|anytls+ws|anytls+wss)
            printf '密码 (password)         = %s\n' "$password"
            printf '传输层安全 (TLS)        = tls（自签证书）\n'
            printf '跳过证书验证 (allowInsecure) = true\n'
            if [ "$proto" != "anytls" ]; then printf 'WebSocket 路径 (path)   = %s\n' "$path"; fi
            ;;
        *)
            printf '用户名 (username)       = %s\n' "$username"
            printf '密码 (password)         = %s\n' "$password"
            ;;
    esac
    echo
    printf '%s客户端配置 (XPK [[outbounds]])%s\n' "$c_bold" "$c_reset"
    echo "# 把下面的 outbounds 加入客户端配置，并让策略组/route.final 指向 tag = \"proxy\""
    for n in 1 2; do
        if [ "$n" = 1 ]; then addr="$ipv4"; family="IPv4"; else addr="$ipv6"; family="IPv6"; fi
        [ -n "$addr" ] || continue
        esc_addr="$(toml_escape "$addr")"
        if [ -n "$ipv4" ] && [ -n "$ipv6" ]; then
            echo "# ---- ${family} ----"
        fi
        echo '[[outbounds]]'
        echo 'tag = "proxy"'
        printf 'type = "%s"\n' "$proto"
        printf 'server = "%s"\n' "$esc_addr"
        printf 'server_port = %s\n' "$port"
        case "$proto" in
            anytls|anytls+ws|anytls+wss)
                printf 'password = "%s"\n' "$password"
                if [ "$proto" != "anytls" ]; then printf 'path = "%s"\n' "$path"; fi
                ;;
            https)
                printf 'username = "%s"\n' "$username"
                printf 'password = "%s"\n' "$password"
                printf 'tls_server_name = "%s"\n' "$esc_addr"
                ;;
            *)
                printf 'username = "%s"\n' "$username"
                printf 'password = "%s"\n' "$password"
                ;;
        esac
        host="$addr"
        case "$host" in *:*) host="[${host}]" ;; esac
        case "$proto" in
            anytls)
                echo "# URL: anytls://${password}@${host}:${port}?insecure=1&allowInsecure=1#${name}"
                ;;
            socks5)
                if command -v base64 >/dev/null 2>&1; then
                    b64="$(printf '%s' "${username}:${password}" | base64 -w 0 2>/dev/null || true)"
                    [ -n "$b64" ] && echo "# URL: socks://${b64}@${host}:${port}#${name}"
                fi
                ;;
            http)
                echo "# URL: http://${username}:${password}@${host}:${port}#${name}"
                ;;
            https)
                echo "# URL: https://${username}:${password}@${host}:${port}#${name}"
                ;;
        esac
        echo
    done
    if [ "$proto" = "anytls+ws" ] || [ "$proto" = "anytls+wss" ]; then
        echo "# AnyTLS+WS/WSS 是 XPK 扩展传输；请使用上面的 XPK 客户端配置，通用 URL 无法表达该组合。"
        echo
    fi
    if [ -z "$ipv4" ] && [ -z "$ipv6" ]; then
        warn "未能自动检测到公网 IP；请把上面的 server 改为服务器实际地址。"
    elif [ -z "$ipv6" ]; then
        info "未检测到公网 IPv6；服务端仍监听 [::]（双栈），可用 IPv4 连接。"
    elif [ -z "$ipv4" ]; then
        info "未检测到公网 IPv4；服务端仍监听 [::]（双栈），可用 IPv6 连接。"
    fi
}

cmd_add() {
    load_env
    local proto="${1:-}" port="${2:-}" pick=""
    if [ -z "$proto" ]; then
        echo
        echo "请选择协议:"
        echo " 1) AnyTLS"
        echo " 2) AnyTLS+WS"
        echo " 3) AnyTLS+WSS"
        echo " 4) SOCKS5"
        echo " 5) HTTP"
        echo " 6) HTTPS"
        read -r -p "请选择 [1-6]: " pick || return 0
        case "$pick" in
            1) proto="anytls" ;;
            2) proto="anytls+ws" ;;
            3) proto="anytls+wss" ;;
            4) proto="socks5" ;;
            5) proto="http" ;;
            6) proto="https" ;;
            *) die "请输入 1-6" ;;
        esac
    fi
    proto="$(printf '%s' "$proto" | tr '[:upper:]' '[:lower:]')"
    case "$proto" in
        socks) proto="socks5" ;;
        anytls|anytls+ws|anytls+wss|socks5|http|https) ;;
        *) die "不支持的协议: $proto（可选 anytls / anytls+ws / anytls+wss / socks5 / http / https）" ;;
    esac

    local default_port
    default_port="$(pick_free_port)"
    if [ -z "$port" ]; then
        read -r -p "请输入端口 [${default_port}]: " port || true
        port="${port:-$default_port}"
    fi
    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "无效端口: $port"
    local name
    name="$(printf '%s' "$proto" | tr '+' '-')-${port}"
    local target
    target="$(conf_path "$name")"
    [ ! -e "$target" ] || die "配置已存在: $name（删除: xpk del $name）"

    local password username="" path=""
    password="$(random_secret)"
    case "$proto" in
        anytls|anytls+ws|anytls+wss) path="/xpk" ;;
        *) username="xpk" ;;
    esac
    local esc_password
    esc_password="$(toml_escape "$password")"

    local tmp="${target}.tmp.$$"
    cat >"$tmp" <<EOF
# Generated by xpk.sh $XPK_VERSION (server inbound)
version = 2
state_file = "state.txt"

[log]
level = "info"
console = false
output = "${XPK_LOG_DIR}/current.log"

[[inbounds]]
tag = "xpk-in"
type = "${proto}"
listen = "::"
port = ${port}
EOF
    case "$proto" in
        anytls|anytls+ws|anytls+wss)
            cat >>"$tmp" <<EOF
password = "${esc_password}"
EOF
            if [ "$proto" != "anytls" ]; then
                printf 'path = "%s"\n' "$path" >>"$tmp"
            fi
            ;;
        socks5)
            cat >>"$tmp" <<EOF
username = "${username}"
password = "${esc_password}"
udp = true
EOF
            ;;
        http|https)
            cat >>"$tmp" <<EOF
username = "${username}"
password = "${esc_password}"
EOF
            ;;
    esac
    cat >>"$tmp" <<EOF

[[outbounds]]
tag = "direct"
type = "direct"

[route]
final = "direct"
udp_final = "direct"
EOF
    chmod 0600 "$tmp"
    printf '校验生成的配置...\n'
    if ! "$XPK_BIN" check -c "$tmp"; then
        rm -f "$tmp"
        die "生成的配置未通过 xpk check"
    fi
    mv -f "$tmp" "$target"
    chmod 0600 "$target"
    ok "已创建服务端配置: ${target}"
    printf '  本机监听: [::]:%s（IPv4 + IPv6）\n' "$port"

    if is_running; then
        service_stop >/dev/null 2>&1 || true
    fi
    ln -sfn "${name}.toml" "$XPK_ACTIVE_CONF"
    printf '%s\n' "$name" >"$XPK_ACTIVE_NAME"
    chmod 0600 "$XPK_ACTIVE_NAME"
    service_start || true

    local ipv4 ipv6
    ipv4="$(detect_public_ip 4)"
    ipv6="$(detect_public_ip 6)"
    if [ -z "$ipv4" ]; then
        ipv4="$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n 1 || true)"
    fi
    if [ -z "$ipv6" ]; then
        ipv6="$(ip -6 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n 1 || true)"
    fi
    print_client_config "$name" "$proto" "$port" "$password" "$username" "$path" "$ipv4" "$ipv6"
}

cmd_del() {
    local name="" yes=0 arg
    for arg in "$@"; do
        case "$arg" in -y|--yes) yes=1 ;; -*) die "未知选项: $arg" ;; *) name="$arg" ;; esac
    done
    [ -n "$name" ] || die "用法: xpk del <name> [-y]"
    valid_name "$name" || die "无效配置名: $name"
    local file active was_running=0
    file="$(conf_path "$name")"
    [ -f "$file" ] || die "找不到配置: $file"
    active="$(active_name)"
    if [ "$yes" != 1 ]; then
        local answer
        read -r -p "删除配置 ${name}？[y/N] " answer || true
        [[ "$answer" =~ ^[yY] ]] || { info "已取消"; return 0; }
    fi
    if [ "$active" = "$name" ]; then
        if is_running; then was_running=1; service_stop >/dev/null || true; fi
        rm -f "$file"
        rm -f "$XPK_ACTIVE_CONF" "$XPK_ACTIVE_NAME"
        local next_f next_name
        next_f=""
        local candidate
        for candidate in "$XPK_DIR_CONF"/*.toml; do
            [ -e "$candidate" ] || continue
            local candidate_name
            candidate_name="$(basename "$candidate")"
            [ "$candidate_name" = "active.toml" ] && continue
            next_f="$candidate_name"
            break
        done
        if [ -n "$next_f" ]; then
            next_name="${next_f%.toml}"
            ln -sfn "$next_f" "$XPK_ACTIVE_CONF"
            printf '%s\n' "$next_name" >"$XPK_ACTIVE_NAME"
            chmod 0600 "$XPK_ACTIVE_NAME"
            info "当前配置已切换为: $next_name"
            if [ "$was_running" = 1 ]; then service_start || true; fi
        else
            warn "已没有剩余配置，服务保持停止"
        fi
    else
        rm -f "$file"
    fi
    ok "已删除配置: $name"
}

cmd_groups() {
    if ! is_running; then die "xpk 未运行，先执行: xpk start"; fi
    local body
    body="$(api_request GET /groups 8)" || die "控制 API 请求失败（端口 ${XPK_CONTROL_PORT}）"
    printf '%s\n' "$body" | pretty_json
}

cmd_switch() {
    local group="${1:-}" member="${2:-}"
    [ -n "$group" ] && [ -n "$member" ] || die "用法: xpk switch <策略组> <节点或成员>"
    if ! is_running; then die "xpk 未运行，先执行: xpk start"; fi
    local eg em resp
    eg="$(urlencode "$group")"
    em="$(urlencode "$member")"
    resp="$(api_request POST "/group/select?tag=${eg}&member=${em}" 10)" || die "切换请求失败"
    printf 'API 响应: %s\n' "$resp"
    sleep 0.8
    info "切换后的策略组:"
    cmd_groups || true
}

cmd_reload() {
    if ! is_running; then die "xpk 未运行，先执行: xpk start"; fi
    printf 'API 响应: '
    api_request POST /reload 25 || die "重载请求失败"
    printf '\n'
}

cmd_api() {
    local method="GET" path=""
    if [ "$#" -eq 1 ]; then path="$1";
    elif [ "$#" -ge 2 ]; then method="${1^^}"; path="$2";
    else die "用法: xpk api [GET|POST] <path>"; fi
    case "$path" in /*) ;; *) die "path 必须以 / 开头，例如 /status" ;; esac
    api_request "$method" "$path" 30 | pretty_json
    printf '\n'
}

cmd_log() {
    local lines=100 follow=0 arg logfile
    for arg in "$@"; do
        case "$arg" in -f|--follow) follow=1 ;; *[!0-9]*|'') die "用法: xpk log [-f] [行数]" ;; *) lines="$arg" ;; esac
    done
    logfile="$(active_log_path)"
    if [ -f "$logfile" ]; then
        if [ "$follow" = 1 ]; then exec tail -n "$lines" -f "$logfile"; fi
        tail -n "$lines" "$logfile"
        return 0
    fi
    if have_systemd; then
        if [ "$follow" = 1 ]; then exec journalctl -u xpk.service -n "$lines" -f --no-pager; fi
        journalctl -u xpk.service -n "$lines" --no-pager
    elif [ -f "$XPK_CONSOLE_LOG" ]; then
        if [ "$follow" = 1 ]; then exec tail -n "$lines" -f "$XPK_CONSOLE_LOG"; fi
        tail -n "$lines" "$XPK_CONSOLE_LOG"
    else
        die "未找到日志文件: $logfile"
    fi
}

cmd_update() {
    local what="${1:-all}"
    case "$what" in core|sh|all) ;; *) die "用法: xpk update [core|sh|all]" ;; esac
    local tmp
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/xpk-update.XXXXXX")"
    local rc=0
    if [ "$what" = core ] || [ "$what" = all ]; then
        printf '下载内核: %s/xpk\n' "$RAW_BASE"
        if download_to "${RAW_BASE}/xpk" "$tmp/xpk" && chmod +x "$tmp/xpk" && "$tmp/xpk" version >/dev/null 2>&1; then
            local was=0
            if is_running; then was=1; fi
            install -m 0755 "$tmp/xpk" "$XPK_BIN"
            ok "内核已更新: $("$XPK_BIN" version 2>/dev/null | head -n 1)"
            [ "$was" = 1 ] && { info "服务运行中，正在重启..."; cmd_restart || rc=1; }
        else
            warn "内核下载或校验失败"; rc=1
        fi
    fi
    if [ "$what" = sh ] || [ "$what" = all ]; then
        printf '下载管理脚本: %s/xpk.sh\n' "$RAW_BASE"
        if download_to "${RAW_BASE}/xpk.sh" "$tmp/xpk.sh" && bash -n "$tmp/xpk.sh"; then
            install -m 0755 "$tmp/xpk.sh" "$XPK_DIR/sh/xpk.sh"
            ok "管理脚本已更新；新命令立即生效"
        else
            warn "xpk.sh 下载或语法校验失败"; rc=1
        fi
    fi
    rm -rf "$tmp"
    return "$rc"
}

cmd_port() {
    load_env
    if [ "$#" -eq 0 ]; then
        printf '控制端口: 127.0.0.1:%s\n' "$XPK_CONTROL_PORT"
        return 0
    fi
    local new="${1:-}"
    [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 1024 ] && [ "$new" -le 65535 ] || die "端口必须是 1024-65535 的数字"
    if [ -f "$XPK_ENV" ]; then
        if grep -q '^XPK_CONTROL_PORT=' "$XPK_ENV"; then
            sed -i "s/^XPK_CONTROL_PORT=.*/XPK_CONTROL_PORT=${new}/" "$XPK_ENV"
        else
            printf '\nXPK_CONTROL_PORT=%s\n' "$new" >>"$XPK_ENV"
        fi
    else
        printf 'XPK_CONTROL_PORT=%s\n' "$new" >"$XPK_ENV"
        chmod 0600 "$XPK_ENV"
    fi
    XPK_CONTROL_PORT="$new"
    if is_running; then
        cmd_restart
    fi
    ok "控制端口已设置为 127.0.0.1:${new}"
}

cmd_reinstall() {
    if [ -f "$XPK_INSTALLER" ]; then
        info "正在重新运行安装脚本（覆盖安装）..."
        exec bash "$XPK_INSTALLER" --force
    fi
    die "缺少 ${XPK_INSTALLER}；请重新下载 install.sh 后执行: bash install.sh --force"
}

cmd_uninstall() {
    local yes=0 arg
    for arg in "$@"; do
        case "$arg" in -y|--yes) yes=1 ;; -*) die "未知选项: $arg" ;; *) die "用法: xpk uninstall [-y]" ;; esac
    done
    if [ "$yes" != 1 ]; then
        local answer
        read -r -p "确定卸载 XPK？将停止服务并删除 /etc/xpk、日志、配置和 /usr/local/bin/xpk [y/N] " answer || true
        [[ "$answer" =~ ^[yY] ]] || { info "已取消"; return 0; }
    fi
    if have_systemd; then
        systemctl disable --now xpk.service >/dev/null 2>&1 || true
    else
        service_stop >/dev/null 2>&1 || true
        if [ -f "$XPK_PID_FILE" ]; then
            local p; p="$(cat "$XPK_PID_FILE" 2>/dev/null || true)"
            if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then kill -9 "$p" 2>/dev/null || true; fi
        fi
    fi
    rm -f "$XPK_UNIT"
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    rm -f "$XPK_CMD"
    rm -rf "$XPK_DIR" "$XPK_LOG_DIR" "$XPK_STATE_DIR"
    ok "XPK 已卸载"
}

cmd_latency() {
    local file
    if [ "$#" -gt 0 ] && [ -f "$(conf_path "$1")" ]; then
        file="$(conf_path "$1")"; shift
    else
        file="$(active_conf)" || die "没有当前配置"
    fi
    if [ "$#" -eq 0 ]; then set -- --all; fi
    "$XPK_BIN" latency -c "$file" "$@"
}

cmd_bin() {
    exec "$XPK_BIN" "$@"
}

menu_pause() {
    if [ -t 0 ]; then
        printf '\n按 Enter 回车键 继续, 或按 Ctrl + C 取消. '
        read -r _ || true
        echo
    fi
}

menu_header() {
    load_env 2>/dev/null || true
    local core_line core_ver status_text
    core_line="$("$XPK_BIN" version 2>/dev/null | head -n 1 || true)"
    core_ver="$(printf '%s' "$core_line" | awk '{print $2}')"
    if is_running; then
        status_text="${c_green}running${c_reset}"
    else
        status_text="${c_red}stopped${c_reset}"
    fi
    printf '\n------------- xpk script %s by nalan033 -------------\n' "$XPK_VERSION"
    printf 'xpk %s: %s\n' "${core_ver:-未知}" "$status_text"
    printf '当前配置: %s\n' "$(active_name)"
    printf '项目(Project): https://github.com/%s\n' "$REPO"
}

choose_config() {
    SELECTED_CONFIG=""
    local names=() f base name i choice
    for f in "$XPK_DIR_CONF"/*.toml; do
        [ -e "$f" ] || continue
        base="$(basename "$f")"
        [ "$base" = "active.toml" ] && continue
        names+=("${base%.toml}")
    done
    if [ "${#names[@]}" -eq 0 ]; then
        warn "当前没有配置文件，先选择「添加配置」"
        return 1
    fi
    echo
    echo "请选择配置:"
    local active
    active="$(active_name)"
    for ((i = 0; i < ${#names[@]}; i++)); do
        name="${names[$i]}"
        if [ "$name" = "$active" ]; then
            printf ' %d) %s *\n' "$((i + 1))" "$name"
        else
            printf ' %d) %s\n' "$((i + 1))" "$name"
        fi
    done
    read -r -p "请选择 [1-${#names[@]}]: " choice || return 1
    [[ "$choice" =~ ^[0-9]+$ ]] || { warn "请输入数字编号"; return 1; }
    if [ "$choice" -lt 1 ] || [ "$choice" -gt "${#names[@]}" ]; then
        warn "编号超出范围"
        return 1
    fi
    SELECTED_CONFIG="${names[$((choice - 1))]}"
}

menu_add() {
    ( cmd_add ) || true
    menu_pause
}

menu_change() {
    local pick
    echo
    echo " 1) 切换当前配置"
    echo " 2) 编辑配置文件（\$EDITOR，默认 vi）"
    echo " 3) 修改控制端口"
    echo " 0) 返回"
    read -r -p "请选择 [0-3]: " pick || return 0
    case "$pick" in
        1)
            choose_config || return 1
            ( cmd_use "$SELECTED_CONFIG" ) || true
            menu_pause
            ;;
        2)
            choose_config || return 1
            local editor="${EDITOR:-vi}" file answer
            if ! command -v "$editor" >/dev/null 2>&1; then
                warn "找不到编辑器: $editor（可设置 EDITOR 环境变量）"
                menu_pause
                return 1
            fi
            file="$(conf_path "$SELECTED_CONFIG")"
            "$editor" "$file" || true
            ( cmd_check "$SELECTED_CONFIG" ) || true
            read -r -p "设为当前配置并重启服务？[y/N]: " answer || true
            if [[ "${answer:-}" =~ ^[yY] ]]; then
                ( cmd_use "$SELECTED_CONFIG" ) || true
            fi
            menu_pause
            ;;
        3)
            local newport
            read -r -p "新控制端口 (1024-65535): " newport || return 0
            ( cmd_port "$newport" ) || true
            menu_pause
            ;;
        0|'') return 0 ;;
        *) warn "请输入 0-3"; return 1 ;;
    esac
}

menu_view() {
    choose_config || return 1
    echo
    ( cmd_show "$SELECTED_CONFIG" ) || true
    menu_pause
}

menu_delete() {
    choose_config || return 1
    ( cmd_del "$SELECTED_CONFIG" ) || true
    menu_pause
}

menu_runtime() {
    local pick
    echo
    echo " 1) 启动"
    echo " 2) 停止"
    echo " 3) 重启"
    echo " 4) 状态"
    echo " 5) 查看日志"
    echo " 6) 延迟测试 --all"
    echo " 0) 返回"
    read -r -p "请选择 [0-6]: " pick || return 0
    case "$pick" in
        1) ( service_start ) || true; menu_pause ;;
        2) ( service_stop ) || true; menu_pause ;;
        3) ( cmd_restart ) || true; menu_pause ;;
        4) ( cmd_status ) || true; menu_pause ;;
        5) ( cmd_log 50 ) || true; menu_pause ;;
        6) ( cmd_latency --all ) || true; menu_pause ;;
        0|'') return 0 ;;
        *) warn "请输入 0-6"; return 1 ;;
    esac
}

menu_update() {
    local pick what
    echo
    echo " 1) 更新 xpk 内核"
    echo " 2) 更新 xpk.sh 管理脚本"
    echo " 3) 全部更新"
    echo " 0) 返回"
    read -r -p "请选择 [0-3]: " pick || return 0
    case "$pick" in
        1) what="core" ;;
        2) what="sh" ;;
        3) what="all" ;;
        0|'') return 0 ;;
        *) warn "请输入 0-3"; return 1 ;;
    esac
    ( cmd_update "$what" ) || true
    menu_pause
}

menu_other() {
    local pick group member newport answer
    echo
    echo " 1) 切换策略组成员"
    echo " 2) 热重载当前配置"
    echo " 3) 校验全部配置"
    echo " 4) 延迟测试 --all"
    echo " 5) 设置控制端口"
    echo " 6) 查看控制 API /status"
    echo " 7) 重装脚本"
    echo " 0) 返回"
    read -r -p "请选择 [0-7]: " pick || return 0
    case "$pick" in
        1)
            ( cmd_groups ) || true
            read -r -p "策略组名: " group || return 0
            read -r -p "成员名: " member || return 0
            ( cmd_switch "$group" "$member" ) || true
            menu_pause
            ;;
        2) ( cmd_reload ) || true; menu_pause ;;
        3) ( cmd_check all ) || true; menu_pause ;;
        4) ( cmd_latency --all ) || true; menu_pause ;;
        5)
            read -r -p "新控制端口 (1024-65535): " newport || return 0
            ( cmd_port "$newport" ) || true
            menu_pause
            ;;
        6) ( cmd_api GET /status ) || true; menu_pause ;;
        7)
            read -r -p "重新运行安装脚本并覆盖当前版本？[y/N]: " answer || true
            if [[ "${answer:-}" =~ ^[yY] ]]; then
                ( cmd_reinstall ) || true
            fi
            menu_pause
            ;;
        0|'') return 0 ;;
        *) warn "请输入 0-7"; return 1 ;;
    esac
}

menu_about() {
    echo
    echo "xpk script v${XPK_VERSION} (nalan033)"
    echo "内核: $("$XPK_BIN" version 2>/dev/null | head -n 1 || true)"
    echo "项目: https://github.com/${REPO}"
    echo "帮助: https://github.com/${REPO}/blob/main/README.md"
    echo "配置目录: ${XPK_DIR_CONF}"
    echo "当前配置: $(active_name)"
    menu_pause
}

menu_main() {
    while true; do
        menu_header
        printf ' 1) 添加配置\n'
        printf ' 2) 更改配置\n'
        printf ' 3) 查看配置\n'
        printf ' 4) 删除配置\n'
        printf ' 5) 运行管理\n'
        printf ' 6) 更新\n'
        printf ' 7) 卸载\n'
        printf ' 8) 帮助\n'
        printf ' 9) 其他\n'
        printf '10) 关于\n'
        local pick
        read -r -p "请选择 [1-10]: " pick || { echo; exit 0; }
        echo
        case "$pick" in
            1) menu_add ;;
            2) menu_change ;;
            3) menu_view ;;
            4) menu_delete ;;
            5) menu_runtime ;;
            6) menu_update ;;
            7)
                ( cmd_uninstall ) || true
                if [ ! -e "$XPK_BIN" ]; then
                    exit 0
                fi
                ;;
            8) show_help; menu_pause ;;
            9) menu_other ;;
            10) menu_about ;;
            0|q|Q|'') echo; exit 0 ;;
            *) warn "请输入 1-10"; sleep 0.6 ;;
        esac
    done
}

cmd_main() {
    if [ "$#" -eq 0 ]; then
        if [ -t 0 ] && [ -t 1 ]; then
            require_root menu; require_installed; load_env; menu_main
        else
            show_help
        fi
        return 0
    fi
    local cmd="$1"; shift || true
    case "$cmd" in
        help|h|-h|--help) show_help ;;
        menu|main) require_root menu; require_installed; load_env; menu_main ;;
        version|v) cmd_version ;;
        status|s) require_root status; require_installed; load_env; cmd_status ;;
        list|ls) require_root list; cmd_list ;;
        show|cat) require_root show; cmd_show "$@" ;;
        use) require_root use; require_installed; cmd_use "$@" ;;
        add) require_root add; require_installed; load_env; cmd_add "$@" ;;
        add-client|client-add) require_root add-client; require_installed; load_env; cmd_add_client "$@" ;;
        remove|rm|delete|del) require_root del; require_installed; cmd_del "$@" ;;
        check|validate) require_root check; require_installed; cmd_check "$@" ;;
        start) require_root start; require_installed; service_start ;;
        stop) require_root stop; require_installed; service_stop ;;
        restart) require_root restart; require_installed; cmd_restart ;;
        log|logs) require_root log; load_env; cmd_log "$@" ;;
        groups|g|group) require_root groups; require_installed; load_env; cmd_groups ;;
        switch|select) require_root switch; require_installed; load_env; cmd_switch "$@" ;;
        reload) require_root reload; require_installed; load_env; cmd_reload ;;
        api|curl) require_root api; require_installed; load_env; cmd_api "$@" ;;
        latency|test|speedtest) require_root latency; require_installed; load_env; cmd_latency "$@" ;;
        update|u) require_root update; require_installed; cmd_update "$@" ;;
        port) require_root port; require_installed; cmd_port "$@" ;;
        reinstall) require_root reinstall; require_installed; cmd_reinstall ;;
        uninstall) require_root uninstall; cmd_uninstall "$@" ;;
        bin|core) require_installed; cmd_bin "$@" ;;
        *) die "未知命令: $cmd（运行 xpk help 查看帮助）" ;;
    esac
}

cmd_main "$@"
