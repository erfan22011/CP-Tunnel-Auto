#!/usr/bin/env bash
set -euo pipefail

# CP-Tunnel Easy Manager & Traffic Monitor
# Compatible with Ubuntu 22.04 / 24.04 and CP-Tunnel v1.0.2+

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

NODE_JSON="/etc/cp-tunnel/node.json"
CPTUNNEL_BIN="/usr/local/bin/cptunnel"

require_root() {
    if [[ $(id -u) -ne 0 ]]; then
        exec sudo -E bash "$0" "$@"
    fi
}

get_role() {
    if [[ -f "$NODE_JSON" ]]; then
        python3 -c 'import json; print(json.load(open("/etc/cp-tunnel/node.json")).get("Role","unknown"))' 2>/dev/null || echo "unknown"
    else
        echo "not-installed"
    fi
}

svc_state() {
    systemctl is-active "$1" 2>/dev/null || echo "inactive"
}

show_status() {
    local role
    role=$(get_role)
    echo -e "${BOLD}${CYAN}=== CP-Tunnel Status & Traffic ===${NC}"
    echo -e "Node Role      : ${BOLD}${role}${NC} ($( [[ "$role" == "upload" ]] && echo "Iran / Entry" || echo "Foreign / Exit" ))"
    echo -e "cp-tunnel      : $( [[ $(svc_state cp-tunnel) == "active" ]] && echo -e "${GREEN}active${NC}" || echo -e "${RED}$(svc_state cp-tunnel)${NC}" )"
    if [[ "$role" == "exit" ]]; then
        echo -e "cp-tunnel-core : $( [[ $(svc_state cp-tunnel-core) == "active" ]] && echo -e "${GREEN}active${NC}" || echo -e "${RED}$(svc_state cp-tunnel-core)${NC}" )"
    fi

    if [[ -x "$CPTUNNEL_BIN" ]]; then
        local status_json
        status_json=$("$CPTUNNEL_BIN" status 2>/dev/null || echo "{}")
        python3 - "$status_json" <<'PY'
import json, sys

def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024.0:
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} PB"

try:
    d = json.loads(sys.argv[1])
except Exception:
    d = {}

if not d:
    print("Traffic stats  : unavailable (service not running)")
    sys.exit(0)

up = d.get("upload_body_bytes", 0)
down = d.get("download_body_bytes", 0)
print(f"Upload Traffic : {fmt_bytes(up)} ({up} bytes)")
print(f"Download Traffic: {fmt_bytes(down)} ({down} bytes)")
print(f"Total Traffic  : {fmt_bytes(up + down)}")
print(f"Active Streams : {d.get('active_streams', 0)} (Accepted: {d.get('accepted_streams', 0)})")
print(f"Errors / Reject: upstream_errors={d.get('upstream_errors', 0)}, busy_rejections={d.get('busy_rejections', 0)}")
cap = d.get("capacity", {})
if cap:
    print(f"Resources      : CPUs={cap.get('CPUs')}, RAM={cap.get('MemoryMiB')} MiB, Sockets={cap.get('Sockets')}, Pools={cap.get('Pools')}")
PY
    fi

    if [[ -f "$NODE_JSON" ]]; then
        echo -e "\n${BOLD}Configured Ports & Panel Routes:${NC}"
        python3 - "$NODE_JSON" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
for key in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr", "DashboardAddr"):
    if cfg.get(key):
        print(f"  {key:15}: {cfg[key]}")
routes = cfg.get("InboundRoutes") or {}
if routes:
    print("  InboundRoutes  :")
    for p, target in routes.items():
        print(f"    {p} -> {target if target else '(relay to exit)'}")
else:
    print("  InboundRoutes  : (none)")
PY
    fi
    echo ""
}

watch_traffic() {
    echo -e "${CYAN}Live Traffic Monitor (refresh every 2s — press Ctrl+C to stop)${NC}"
    python3 - <<'PY'
import json, subprocess, time, sys

def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024.0:
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} PB"

prev_up = None
prev_down = None
prev_t = None

try:
    while True:
        try:
            raw = subprocess.check_output(["/usr/local/bin/cptunnel", "status"], text=True, stderr=subprocess.DEVNULL)
            d = json.loads(raw)
        except Exception:
            d = {}
        now = time.time()
        up = d.get("upload_body_bytes", 0)
        down = d.get("download_body_bytes", 0)
        active = d.get("active_streams", 0)
        role = d.get("role", "?")
        up_rate = 0.0
        down_rate = 0.0
        if prev_t is not None and now > prev_t:
            dt = now - prev_t
            up_rate = max(0.0, (up - prev_up) / dt)
            down_rate = max(0.0, (down - prev_down) / dt)
        prev_up, prev_down, prev_t = up, down, now
        sys.stdout.write(
            f"\r[{role}] Active: {active:<4} | "
            f"Up: {fmt_bytes(up)} ({fmt_bytes(up_rate)}/s) | "
            f"Down: {fmt_bytes(down)} ({fmt_bytes(down_rate)}/s)   "
        )
        sys.stdout.flush()
        time.sleep(2)
except KeyboardInterrupt:
    print("\nStopped.")
PY
}

restart_services() {
    local role
    role=$(get_role)
    echo -e "${YELLOW}Restarting CP-Tunnel services...${NC}"
    if [[ "$role" == "exit" ]]; then
        systemctl restart cp-tunnel-core
    fi
    systemctl restart cp-tunnel
    sleep 1
    echo -e "${GREEN}Done.${NC} cp-tunnel=$(svc_state cp-tunnel)"
}

start_stop_menu() {
    local role
    role=$(get_role)
    echo "1) Start services"
    echo "2) Stop services"
    echo "0) Back"
    read -rp "Choice: " ch
    case "$ch" in
        1)
            [[ "$role" == "exit" ]] && systemctl start cp-tunnel-core
            systemctl start cp-tunnel
            echo -e "${GREEN}Started.${NC}"
            ;;
        2)
            systemctl stop cp-tunnel
            [[ "$role" == "exit" ]] && systemctl stop cp-tunnel-core
            echo -e "${YELLOW}Stopped.${NC}"
            ;;
    esac
}

add_panel_route() {
    local role path target
    role=$(get_role)
    read -rp "Enter XHTTP path (leave empty for random /connect/<hex>): " path
    if [[ -z "$path" ]]; then
        path="/connect/$(openssl rand -hex 8)"
        echo -e "Generated path: ${BOLD}${path}${NC}"
    fi
    if [[ "$role" == "exit" ]]; then
        read -rp "Enter local panel inbound address (default 127.0.0.1:19101): " target
        target="${target:-127.0.0.1:19101}"
        "$CPTUNNEL_BIN" panel add "$path" "$target"
    else
        "$CPTUNNEL_BIN" panel add "$path" -
    fi
    systemctl restart cp-tunnel
    echo -e "${GREEN}Route added and cp-tunnel restarted.${NC}"
    if [[ "$role" == "exit" ]]; then
        echo -e "${CYAN}Remember to run the same path on the Iran (upload) server:${NC}"
        echo -e "  sudo cptunnel panel add $path - && sudo systemctl restart cp-tunnel"
    fi
}

remove_panel_route() {
    if [[ ! -f "$NODE_JSON" ]]; then
        echo "node.json not found."
        return
    fi
    python3 - "$NODE_JSON" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
routes = cfg.get("InboundRoutes") or {}
for i, (k, v) in enumerate(routes.items(), 1):
    print(f"{i}) {k} -> {v}")
PY
    read -rp "Enter exact path to remove (e.g. /connect/xxxx, or empty to cancel): " path
    [[ -z "$path" ]] && return
    python3 - "$NODE_JSON" "$path" <<'PY'
import json, sys
p, target = sys.argv[1], sys.argv[2]
cfg = json.load(open(p))
routes = cfg.get("InboundRoutes") or {}
if target in routes:
    del routes[target]
    cfg["InboundRoutes"] = routes
    with open(p, "w") as f:
        json.dump(cfg, f, indent=2)
    print("Removed:", target)
else:
    print("Path not found:", target)
PY
    systemctl restart cp-tunnel
    echo -e "${GREEN}cp-tunnel restarted.${NC}"
}

user_menu() {
    local role
    role=$(get_role)
    if [[ "$role" != "exit" ]]; then
        echo -e "${YELLOW}User management is only available on the Foreign (exit) server.${NC}"
        return
    fi
    echo "1) List users"
    echo "2) Add user"
    echo "3) Remove user"
    echo "4) Get user VLESS link"
    echo "5) Get user JSON config"
    echo "0) Back"
    read -rp "Choice: " ch
    case "$ch" in
        1) "$CPTUNNEL_BIN" user list ;;
        2)
            read -rp "Username: " u
            [[ -n "$u" ]] && "$CPTUNNEL_BIN" user add "$u" && systemctl restart cp-tunnel-core && "$CPTUNNEL_BIN" user link "$u"
            ;;
        3)
            read -rp "Username: " u
            [[ -n "$u" ]] && "$CPTUNNEL_BIN" user remove "$u" && systemctl restart cp-tunnel-core
            ;;
        4)
            read -rp "Username: " u
            [[ -n "$u" ]] && "$CPTUNNEL_BIN" user link "$u"
            ;;
        5)
            read -rp "Username: " u
            [[ -n "$u" ]] && "$CPTUNNEL_BIN" user json "$u"
            ;;
    esac
}

check_ssl() {
    if [[ -f /etc/cp-tunnel/public.pem ]]; then
        echo -e "${CYAN}Active Tunnel Certificate (/etc/cp-tunnel/public.pem):${NC}"
        openssl x509 -in /etc/cp-tunnel/public.pem -noout -subject -issuer -dates
    else
        echo "No /etc/cp-tunnel/public.pem found."
    fi
}

main_menu() {
    while true; do
        echo -e "\n${BOLD}${CYAN}╔══════════════════════════════════════╗${NC}"
        echo -e "${BOLD}${CYAN}║     CP-Tunnel Easy Manager (cp-mgr)  ║${NC}"
        echo -e "${BOLD}${CYAN}╚══════════════════════════════════════╝${NC}"
        echo -e "Role: ${BOLD}$(get_role)${NC} | Service: ${BOLD}$(svc_state cp-tunnel)${NC}"
        echo "1) Status & Traffic Summary (Upload / Download)"
        echo "2) Live Traffic Monitor (Real-time)"
        echo "3) Restart Tunnel"
        echo "4) Start / Stop Tunnel"
        echo "5) Add Panel Route / Port"
        echo "6) Remove Panel Route"
        echo "7) Manage Tunnel Users (Exit node)"
        echo "8) View Recent Logs"
        echo "9) Check SSL Certificate"
        echo "10) Open Built-in cptunnel Menu"
        echo "0) Exit"
        read -rp "Select option: " opt
        case "$opt" in
            1) show_status ;;
            2) watch_traffic ;;
            3) restart_services ;;
            4) start_stop_menu ;;
            5) add_panel_route ;;
            6) remove_panel_route ;;
            7) user_menu ;;
            8) journalctl -u cp-tunnel -n 40 --no-pager ;;
            9) check_ssl ;;
            10) "$CPTUNNEL_BIN" ;;
            0) exit 0 ;;
            *) echo -e "${RED}Invalid option${NC}" ;;
        esac
    done
}

require_root "$@"

case "${1:-}" in
    status|traffic) show_status ;;
    watch) watch_traffic ;;
    restart) restart_services ;;
    logs) journalctl -u cp-tunnel -n 40 --no-pager ;;
    *) main_menu ;;
esac
