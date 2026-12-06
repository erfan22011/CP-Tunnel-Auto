#!/usr/bin/env bash
set -euo pipefail

# CP-Tunnel Simple Manager & Traffic Monitor (cp-mgr)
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

    echo -e "${BOLD}${CYAN}=== CP-Tunnel Status & Traffic (Tunnel Ports Only) ===${NC}"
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

try:
    d = json.loads(sys.argv[1])
except Exception:
    d = {}

node_path = sys.argv[2]
cfg = {}
if os.path.exists(node_path):
    try:
        with open(node_path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
    except Exception:
        cfg = {}
routes = cfg.get("InboundRoutes") or {}

role = d.get("role", cfg.get("Role", "unknown"))
t_up = d.get("upload_body_bytes", 0)
t_down = d.get("download_body_bytes", 0)

print("\n--- CP-Tunnel Traffic (Exclusive) ---")
if role == "upload":
    print(f"1) Tunnel Upload (Iran -> Foreign)   : {fmt_bytes(t_up)}")
    print(f"2) Tunnel Download (via Iran)        : {fmt_bytes(t_down)}")
    print(f"3) Total Tunnel Relay (Iran)         : {fmt_bytes(t_up + t_down)}")
else:
    print(f"1) Tunnel Upload (Raw XHTTP, Iran->Exit) : {fmt_bytes(t_up)}")
    print(f"2) Direct Download (Raw XHTTP, Exit->Usr): {fmt_bytes(t_down)}")
    if os.path.exists("/etc/x-ui/x-ui.db"):
        try:
            ports = []
            for target in routes.values():
                if target and ":" in target:
                    try:
                        ports.append(int(target.rsplit(":", 1)[1]))
                    except ValueError:
                        pass
            conn = sqlite3.connect("file:/etc/x-ui/x-ui.db?mode=ro", uri=True, timeout=2)
            if ports:
                q = f"SELECT SUM(up), SUM(down) FROM inbounds WHERE port IN ({','.join('?'*len(ports))})"
                row = conn.execute(q, ports).fetchone()
            else:
                row = conn.execute("SELECT SUM(up), SUM(down) FROM inbounds WHERE remark='CP-Tunnel'").fetchone()
            conn.close()
            p_up = (row[0] or 0) if row else 0
            p_dn = (row[1] or 0) if row else 0
            print(f"3) Panel User Upload (3x-ui, Decrypted)  : {fmt_bytes(p_up)}")
            print(f"4) Panel User Download (3x-ui, Decrypted): {fmt_bytes(p_dn)}")
        except Exception:
            pass

print(f"\nActive Streams : {d.get('active_streams', 0)} (Accepted: {d.get('accepted_streams', 0)})")
print(f"Errors         : upstream={d.get('upstream_errors', 0)}, busy_reject={d.get('busy_rejections', 0)}")

if cfg:
    print("\n--- Tunneled Ports & Routes ---")
    for key in ("PublicListen", "BackListen", "Upload", "Download", "Backhaul", "PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr", "DashboardAddr"):
        if cfg.get(key):
            print(f"  {key:14}: {cfg[key]}")
    if routes:
        for p, target in routes.items():
            print(f"  Route {p} -> {target if target else '(relay to exit)'}")
    else:
        print("  Routes        : (none)")
PY
    echo ""
}

watch_traffic() {
    echo -e "${CYAN}Live CP-Tunnel Traffic Monitor (every 2s — Ctrl+C to stop)${NC}"
    python3 - <<'PY'
import json, subprocess, time, sys

def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024.0:
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} PB"

prev = None
try:
    while True:
        try:
            d = json.loads(subprocess.check_output(["/usr/local/bin/cptunnel", "status"], text=True, stderr=subprocess.DEVNULL))
        except Exception:
            d = {}
        now = time.time()
        up, dn = d.get("upload_body_bytes", 0), d.get("download_body_bytes", 0)
        active = d.get("active_streams", 0)
        role = d.get("role", "?")
        if prev:
            dt = max(0.1, now - prev[0])
            r_up = max(0.0, (up - prev[1]) / dt)
            r_dn = max(0.0, (dn - prev[2]) / dt)
        else:
            r_up = r_dn = 0.0
        prev = (now, up, dn)
        sys.stdout.write(
            f"\r[{role}] Streams:{active:<3} | Up:{fmt_bytes(up)} ({fmt_bytes(r_up)}/s) "
            f"| Down:{fmt_bytes(dn)} ({fmt_bytes(r_dn)}/s)   "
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
            if [[ "$path" == *".."* || ! "$path" =~ ^/[A-Za-z0-9._/-]{1,64}$ ]]; then
                echo -e "${RED}Invalid path.${NC}"
                return
            fi
            if [[ "$role" == "exit" ]]; then
                read -rp "Local panel port (default 19101): " lport
                lport="${lport:-19101}"
                if [[ ! "$lport" =~ ^[0-9]+$ ]] || (( lport < 1 || lport > 65535 )); then
                    echo -e "${RED}Invalid port.${NC}"
                    return
                fi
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
with open(sys.argv[1], "r", encoding="utf-8") as f:
    routes = json.load(f).get("InboundRoutes") or {}
for i, (k, v) in enumerate(routes.items(), 1):
    print(f"{i}) {k} -> {v}")
PY
            read -rp "Exact path to remove (or empty to cancel): " path
            [[ -z "$path" ]] && return
            python3 - "$NODE_JSON" "$path" <<'PY'
import json, os, subprocess, sys, tempfile
p, target = sys.argv[1], sys.argv[2]
with open(p, "r", encoding="utf-8") as f:
    old_cfg = json.load(f)
routes = old_cfg.get("InboundRoutes") or {}
if target not in routes:
    print("Path not found.")
    sys.exit(1)
new_cfg = json.loads(json.dumps(old_cfg))
del new_cfg["InboundRoutes"][target]

def atomic_write(data):
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=os.path.dirname(p))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, p)

atomic_write(new_cfg)
try:
    subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
    print("Removed:", target)
except subprocess.CalledProcessError:
    atomic_write(old_cfg)
    subprocess.call(["systemctl", "restart", "cp-tunnel"])
    print("Restart failed; rolled back.")
    sys.exit(1)
PY
            ;;
        3)
            python3 - "$NODE_JSON" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    cfg = json.load(f)
for k in ("PublicListen", "BackListen", "Upload", "Download", "Backhaul", "PublicAddr", "UploadAddr", "DownloadAddr", "BackhaulAddr", "ListenAddr"):
    if cfg.get(k):
        print(f"  {k}: {cfg[k]}")
PY
            read -rp "Field name to change port (e.g. ListenAddr / PublicAddr / BackhaulAddr): " field
            read -rp "New port number (1024-65535): " newport
            [[ -z "$field" || -z "$newport" ]] && return
            if [[ ! "$newport" =~ ^[0-9]+$ ]] || (( newport < 1024 || newport > 65535 )); then
                echo -e "${RED}Invalid port (must be 1024-65535).${NC}"
                return
            fi
            python3 - "$NODE_JSON" "$field" "$newport" <<'PY'
import json, os, socket, subprocess, sys, tempfile
p, field, newport = sys.argv[1], sys.argv[2], int(sys.argv[3])
for family, addr in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")):
    try:
        s = socket.socket(family, socket.SOCK_STREAM)
    except OSError:
        continue
    try:
        if family == socket.AF_INET6:
            s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        s.bind((addr, newport))
    except OSError:
        print(f"Port {newport} is already in use!")
        sys.exit(1)
    finally:
        s.close()

with open(p, "r", encoding="utf-8") as f:
    old_cfg = json.load(f)
val = old_cfg.get(field)
if not val or ":" not in str(val):
    print("Invalid or missing field:", field)
    sys.exit(1)
new_cfg = json.loads(json.dumps(old_cfg))
host = str(val).rsplit(":", 1)[0]
new_cfg[field] = f"{host}:{newport}"
if field == "PublicListen":
    paired = "Download" if new_cfg.get("Role") == "exit" else "Upload"
    if new_cfg.get(paired) and ":" in str(new_cfg[paired]):
        new_cfg[paired] = f"{str(new_cfg[paired]).rsplit(':', 1)[0]}:{newport}"
elif field == "BackListen" and new_cfg.get("Backhaul") and ":" in str(new_cfg["Backhaul"]):
    new_cfg["Backhaul"] = f"{str(new_cfg['Backhaul']).rsplit(':', 1)[0]}:{newport}"

def atomic_write(data):
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=os.path.dirname(p))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, p)

atomic_write(new_cfg)
try:
    subprocess.check_call(["systemctl", "restart", "cp-tunnel"])
    print(f"Updated {field} -> {new_cfg[field]} and restarted cp-tunnel.")
except subprocess.CalledProcessError:
    atomic_write(old_cfg)
    subprocess.call(["systemctl", "restart", "cp-tunnel"])
    print("cp-tunnel failed to restart on new port; rolled back to previous config.")
    sys.exit(1)
PY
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
        2) read -rp "Username: " u; [[ "$u" =~ ^[A-Za-z0-9._-]{1,32}$ ]] && "$CPTUNNEL_BIN" user add "$u" && systemctl restart cp-tunnel-core && "$CPTUNNEL_BIN" user link "$u" || echo -e "${RED}Invalid username.${NC}" ;;
        3) read -rp "Username: " u; [[ "$u" =~ ^[A-Za-z0-9._-]{1,32}$ ]] && "$CPTUNNEL_BIN" user remove "$u" && systemctl restart cp-tunnel-core || echo -e "${RED}Invalid username.${NC}" ;;
        4) read -rp "Username: " u; [[ "$u" =~ ^[A-Za-z0-9._-]{1,32}$ ]] && "$CPTUNNEL_BIN" user link "$u" || echo -e "${RED}Invalid username.${NC}" ;;
        5) read -rp "Username: " u; [[ "$u" =~ ^[A-Za-z0-9._-]{1,32}$ ]] && "$CPTUNNEL_BIN" user json "$u" || echo -e "${RED}Invalid username.${NC}" ;;
    esac
}

main_menu() {
    while true; do
        echo -e "\n${BOLD}${CYAN}=== CP-Tunnel Manager (cp-mgr) ===${NC}"
        echo -e "Role: ${BOLD}$(get_role)${NC} | Status: ${BOLD}$(svc_state cp-tunnel)${NC}"
        echo "1) Status & Traffic (Tunnel Only)"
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
