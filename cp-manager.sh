#!/usr/bin/env bash
set -euo pipefail

# CP-Tunnel Simple Manager & 4-Way Traffic Monitor (cp-mgr)
# Self-hosted via https://github.com/erfan22011/CP-Tunnel-Auto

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
    local role status_json
    role=$(get_role)
    status_json="{}"
    [[ -x "$CPTUNNEL_BIN" ]] && status_json=$("$CPTUNNEL_BIN" status 2>/dev/null || echo "{}")

    echo -e "${BOLD}${CYAN}=== CP-Tunnel Status & 4-Way Traffic ===${NC}"
    echo -e "Role           : ${BOLD}${role}${NC} ($( [[ "$role" == "upload" ]] && echo "Iran / Entry" || echo "Foreign / Exit" ))"
    echo -e "cp-tunnel      : $( [[ $(svc_state cp-tunnel) == "active" ]] && echo -e "${GREEN}active${NC}" || echo -e "${RED}$(svc_state cp-tunnel)${NC}" )"
    if [[ "$role" == "exit" ]]; then
        echo -e "cp-tunnel-core : $( [[ $(svc_state cp-tunnel-core) == "active" ]] && echo -e "${GREEN}active${NC}" || echo -e "${RED}$(svc_state cp-tunnel-core)${NC}" )"
    fi

    python3 - "$status_json" "$NODE_JSON" <<'PY'
import json, os, sqlite3, sys

def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024.0:
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} PB"

def get_nic_bytes():
    rx = tx = 0
    try:
        with open("/proc/net/dev") as f:
            for line in f.readlines()[2:]:
                iface, rest = line.split(":", 1)
                iface = iface.strip()
                if iface == "lo" or iface.startswith(("docker", "veth", "br-")):
                    continue
                cols = rest.split()
                rx += int(cols[0])
                tx += int(cols[8])
    except Exception:
        pass
    return rx, tx

try:
    d = json.loads(sys.argv[1])
except Exception:
    d = {}

role = d.get("role", "unknown")
t_up = d.get("upload_body_bytes", 0)
t_down = d.get("download_body_bytes", 0)
nic_rx, nic_tx = get_nic_bytes()

print("\n--- 4-Way Traffic Summary ---")
if role == "upload":
    print(f"1) Tunnel Upload (Iran -> Foreign) : {fmt_bytes(t_up)}")
    print(f"2) Tunnel Download (via Iran)      : {fmt_bytes(t_down)}")
    print(f"3) Server NIC Upload (TX)          : {fmt_bytes(nic_tx)}")
    print(f"4) Server NIC Download (RX)        : {fmt_bytes(nic_rx)}")
else:
    print(f"1) Tunnel Upload (from Iran)       : {fmt_bytes(t_up)}")
    print(f"2) Tunnel/Direct Download (Exit)   : {fmt_bytes(t_down)}")
    print(f"3) Foreign NIC Upload (TX)         : {fmt_bytes(nic_tx)}")
    print(f"4) Foreign NIC Download (RX)       : {fmt_bytes(nic_rx)}")

if os.path.exists("/etc/x-ui/x-ui.db"):
    try:
        conn = sqlite3.connect("/etc/x-ui/x-ui.db")
        row = conn.execute("SELECT SUM(up), SUM(down) FROM inbounds WHERE remark='CP-Tunnel'").fetchone()
        conn.close()
        if row and (row[0] is not None or row[1] is not None):
            print(f"   3x-ui CP-Tunnel Inbound (Up/Dn) : {fmt_bytes(row[0] or 0)} / {fmt_bytes(row[1] or 0)}")
    except Exception:
        pass

print(f"\nActive Streams : {d.get('active_streams', 0)} (Accepted: {d.get('accepted_streams', 0)})")
print(f"Errors         : upstream={d.get('upstream_errors', 0)}, busy_reject={d.get('busy_rejections', 0)}")

node_path = sys.argv[2]
if os.path.exists(node_path):
    cfg = json.load(open(node_path))
    print("\n--- Ports & Panel Routes ---")
    for key in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr", "DashboardAddr"):
        if cfg.get(key):
            print(f"  {key:14}: {cfg[key]}")
    routes = cfg.get("InboundRoutes") or {}
    if routes:
        for p, target in routes.items():
            print(f"  Route {p} -> {target if target else '(relay to exit)'}")
    else:
        print("  Routes        : (none)")
PY
    echo ""
}

watch_traffic() {
    echo -e "${CYAN}Live 4-Way Traffic Monitor (every 2s — Ctrl+C to stop)${NC}"
    python3 - <<'PY'
import json, subprocess, time, sys

def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024.0:
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} PB"

def get_nic():
    rx = tx = 0
    with open("/proc/net/dev") as f:
        for line in f.readlines()[2:]:
            iface, rest = line.split(":", 1)
            iface = iface.strip()
            if iface == "lo" or iface.startswith(("docker", "veth", "br-")):
                continue
            cols = rest.split()
            rx += int(cols[0])
            tx += int(cols[8])
    return rx, tx

prev = None
try:
    while True:
        try:
            d = json.loads(subprocess.check_output(["/usr/local/bin/cptunnel", "status"], text=True, stderr=subprocess.DEVNULL))
        except Exception:
            d = {}
        now = time.time()
        up, dn = d.get("upload_body_bytes", 0), d.get("download_body_bytes", 0)
        rx, tx = get_nic()
        active = d.get("active_streams", 0)
        if prev:
            dt = max(0.1, now - prev[0])
            r_up = max(0.0, (up - prev[1]) / dt)
            r_dn = max(0.0, (dn - prev[2]) / dt)
            r_tx = max(0.0, (tx - prev[3]) / dt)
            r_rx = max(0.0, (rx - prev[4]) / dt)
        else:
            r_up = r_dn = r_tx = r_rx = 0.0
        prev = (now, up, dn, tx, rx)
        sys.stdout.write(
            f"\rStreams:{active:<3} | TunUp:{fmt_bytes(up)}({fmt_bytes(r_up)}/s) "
            f"| TunDn:{fmt_bytes(dn)}({fmt_bytes(r_dn)}/s) "
            f"| NIC_TX:{fmt_bytes(r_tx)}/s | NIC_RX:{fmt_bytes(r_rx)}/s   "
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
    echo -e "${YELLOW}Restarting tunnel services...${NC}"
    [[ "$role" == "exit" ]] && systemctl restart cp-tunnel-core
    systemctl restart cp-tunnel
    sleep 1
    echo -e "${GREEN}Done.${NC} cp-tunnel=$(svc_state cp-tunnel)"
}

port_menu() {
    local role
    role=$(get_role)
    echo -e "\n${CYAN}--- Port & Route Management ---${NC}"
    echo "1) Add panel port/route"
    echo "2) Remove panel port/route"
    echo "3) Change main tunnel port (Upload / Download / Backhaul)"
    echo "0) Back"
    read -rp "Choice: " ch
    case "$ch" in
        1)
            read -rp "XHTTP path (empty = random /connect/<hex>): " path
            [[ -z "$path" ]] && path="/connect/$(openssl rand -hex 8)"
            if [[ "$role" == "exit" ]]; then
                read -rp "Local panel port (default 19101): " lport
                lport="${lport:-19101}"
                "$CPTUNNEL_BIN" panel add "$path" "127.0.0.1:$lport"
            else
                "$CPTUNNEL_BIN" panel add "$path" -
            fi
            systemctl restart cp-tunnel
            echo -e "${GREEN}Added $path and restarted cp-tunnel.${NC}"
            ;;
        2)
            python3 - "$NODE_JSON" <<'PY'
import json, sys
routes = json.load(open(sys.argv[1])).get("InboundRoutes") or {}
for i, (k, v) in enumerate(routes.items(), 1):
    print(f"{i}) {k} -> {v}")
PY
            read -rp "Exact path to remove (or empty to cancel): " path
            [[ -z "$path" ]] && return
            python3 - "$NODE_JSON" "$path" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
routes = cfg.get("InboundRoutes") or {}
if sys.argv[2] in routes:
    del routes[sys.argv[2]]
    cfg["InboundRoutes"] = routes
    json.dump(cfg, open(sys.argv[1], "w"), indent=2)
    print("Removed:", sys.argv[2])
else:
    print("Path not found.")
PY
            systemctl restart cp-tunnel
            echo -e "${GREEN}Restarted cp-tunnel.${NC}"
            ;;
        3)
            python3 - "$NODE_JSON" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
for k in ("PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr"):
    if cfg.get(k):
        print(f"  {k}: {cfg[k]}")
PY
            read -rp "Field name to change port (e.g. ListenAddr / PublicAddr / BackhaulAddr): " field
            read -rp "New port number (1024-65535): " newport
            [[ -z "$field" || -z "$newport" ]] && return
            python3 - "$NODE_JSON" "$field" "$newport" <<'PY'
import json, sys
p, field, newport = sys.argv[1], sys.argv[2], sys.argv[3]
cfg = json.load(open(p))
val = cfg.get(field)
if not val or ":" not in str(val):
    print("Invalid or missing field:", field)
    sys.exit(1)
host = str(val).rsplit(":", 1)[0]
cfg[field] = f"{host}:{newport}"
json.dump(cfg, open(p, "w"), indent=2)
print(f"Updated {field} -> {cfg[field]}")
PY
            systemctl restart cp-tunnel
            echo -e "${GREEN}Port updated and cp-tunnel restarted. (Update the matching node/client if needed)${NC}"
            ;;
    esac
}

user_menu() {
    local role
    role=$(get_role)
    if [[ "$role" != "exit" ]]; then
        echo -e "${YELLOW}User management is only on the Foreign (exit) server.${NC}"
        return
    fi
    echo "1) List users  2) Add user  3) Remove user  4) User VLESS link  5) User JSON  0) Back"
    read -rp "Choice: " ch
    case "$ch" in
        1) "$CPTUNNEL_BIN" user list ;;
        2) read -rp "Username: " u; [[ -n "$u" ]] && "$CPTUNNEL_BIN" user add "$u" && systemctl restart cp-tunnel-core && "$CPTUNNEL_BIN" user link "$u" ;;
        3) read -rp "Username: " u; [[ -n "$u" ]] && "$CPTUNNEL_BIN" user remove "$u" && systemctl restart cp-tunnel-core ;;
        4) read -rp "Username: " u; [[ -n "$u" ]] && "$CPTUNNEL_BIN" user link "$u" ;;
        5) read -rp "Username: " u; [[ -n "$u" ]] && "$CPTUNNEL_BIN" user json "$u" ;;
    esac
}

main_menu() {
    while true; do
        echo -e "\n${BOLD}${CYAN}=== CP-Tunnel Manager (cp-mgr) ===${NC}"
        echo -e "Role: ${BOLD}$(get_role)${NC} | Status: ${BOLD}$(svc_state cp-tunnel)${NC}"
        echo "1) Status & 4-Way Traffic"
        echo "2) Live Traffic Monitor"
        echo "3) Restart Tunnel"
        echo "4) Ports & Routes (Add / Remove / Change)"
        echo "5) Users (Exit node)"
        echo "6) View Logs"
        echo "7) Start / Stop Service"
        echo "0) Exit"
        read -rp "Select: " opt
        case "$opt" in
            1) show_status ;;
            2) watch_traffic ;;
            3) restart_services ;;
            4) port_menu ;;
            5) user_menu ;;
            6) journalctl -u cp-tunnel -n 40 --no-pager ;;
            7)
                local role; role=$(get_role)
                read -rp "1) Start  2) Stop: " s
                if [[ "$s" == "1" ]]; then
                    [[ "$role" == "exit" ]] && systemctl start cp-tunnel-core
                    systemctl start cp-tunnel
                elif [[ "$s" == "2" ]]; then
                    systemctl stop cp-tunnel
                    [[ "$role" == "exit" ]] && systemctl stop cp-tunnel-core
                fi
                ;;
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
