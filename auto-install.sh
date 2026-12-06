#!/usr/bin/env bash
set -euo pipefail

# CP-Tunnel Automated Installer & Manager Setup (Self-Hosted)
# Repository: https://github.com/erfan22011/CP-Tunnel-Auto

REPO_SELF="erfan22011/CP-Tunnel-Auto"
VERSION="v1.0.0"
FINGERPRINT="3cc3ca28c9931e499ceb2d5f4a8166a7203e96d7d14431c8377823d57f3bfa10"
RAW_BASE="https://raw.githubusercontent.com/$REPO_SELF/main"

[[ $(id -u) -eq 0 ]] || { echo "Please run as root (sudo bash auto-install.sh)"; exit 1; }

TMP_DIRS=()
cleanup_tmp() {
    for d in "${TMP_DIRS[@]:-}"; do
        [[ -n "$d" && -d "$d" ]] && rm -rf -- "$d"
    done
}
trap cleanup_tmp EXIT

validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 )) || { echo "Invalid port: $p" >&2; exit 1; }
}

validate_domain() {
    local d="$1"
    [[ "$d" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || { echo "Invalid domain: $d" >&2; exit 1; }
}

install_mgr() {
    local script_dir
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$script_dir/cp-manager.sh" ]]; then
        install -m 0755 "$script_dir/cp-manager.sh" /usr/local/bin/cp-mgr
    else
        curl -fsSL "$RAW_BASE/cp-manager.sh" -o /usr/local/bin/cp-mgr
        chmod 0755 /usr/local/bin/cp-mgr
    fi
    echo "Installed management tool: run 'sudo cp-mgr' anytime."
}

download_verified_release() {
    local arch tmp base asset
    case "$(uname -s):$(uname -m)" in
        Linux:x86_64) arch="amd64" ;;
        Linux:aarch64|Linux:arm64) arch="arm64" ;;
        *) echo "Unsupported OS/arch. Use Linux amd64 or arm64." >&2; exit 1 ;;
    esac
    for tool in curl openssl sha256sum tar awk python3; do
        command -v "$tool" >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$tool"; }
    done
    tmp=$(mktemp -d)
    TMP_DIRS+=("$tmp")
    base="https://github.com/$REPO_SELF/releases/download/$VERSION"
    asset="cp-tunnel-linux-$arch.tar.gz"
    for f in release-public.pem SHA256SUMS SHA256SUMS.sig "$asset"; do
        curl --proto '=https' --proto-redir '=https' -fLsS --retry 2 "$base/$f" -o "$tmp/$f"
    done
    test "$(openssl pkey -pubin -in "$tmp/release-public.pem" -outform DER | sha256sum | awk '{print $1}')" = "$FINGERPRINT"
    openssl dgst -sha256 -verify "$tmp/release-public.pem" -signature "$tmp/SHA256SUMS.sig" "$tmp/SHA256SUMS"
    (cd "$tmp" && awk -v file="$asset" '$2==file' SHA256SUMS | sha256sum -c -)
    tar -xzf "$tmp/$asset" -C "$tmp"
    # Fix Ubuntu 22.04 systemd 249 (%d specifier requires systemd >= 250)
    sed -i 's/systemd_version >= 247/systemd_version >= 250/' "$tmp/cp-tunnel-linux-$arch/install.sh"
    echo "$tmp/cp-tunnel-linux-$arch"
}

issue_cert_if_needed() {
    local domain="$1"
    if [[ -s "/etc/letsencrypt/live/$domain/fullchain.pem" && -s "/etc/letsencrypt/live/$domain/privkey.pem" ]]; then
        echo "Existing Let's Encrypt certificate found for $domain."
        return 0
    fi
    command -v certbot >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq certbot; }
    certbot certonly --standalone -d "$domain" --non-interactive --agree-tos --register-unsafely-without-email
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    printf '#!/bin/sh\nsystemctl restart cp-tunnel\n' > /etc/letsencrypt/renewal-hooks/deploy/cp-tunnel.sh
    chmod +x /etc/letsencrypt/renewal-hooks/deploy/cp-tunnel.sh
}

pick_random_port() {
    python3 - <<'PY'
import random, socket
for _ in range(200):
    p = random.randint(24000, 58000)
    s = socket.socket()
    try:
        s.bind(("0.0.0.0", p))
        s.close()
        print(p)
        break
    except OSError:
        s.close()
PY
}

setup_public_dashboard() {
    local domain="$1" script_dir dport duser dpass ir_ip ir_user
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx apache2-utils

    if [[ -f "$script_dir/cp-dash-proxy.py" ]]; then
        install -m 0755 "$script_dir/cp-dash-proxy.py" /usr/local/bin/cp-dash-proxy
    else
        curl -fsSL "$RAW_BASE/cp-dash-proxy.py" -o /usr/local/bin/cp-dash-proxy
        chmod 0755 /usr/local/bin/cp-dash-proxy
    fi

    cat > /etc/systemd/system/cp-dash-proxy.service <<'UNIT'
[Unit]
Description=CP-Tunnel Dashboard Proxy
After=network.target cp-tunnel.service

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/cp-dash-proxy
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
RestrictSUIDSGID=yes
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now cp-dash-proxy

    dport=$(pick_random_port)
    read -rp "Dashboard HTTPS port [$dport]: " in_dp
    dport="${in_dp:-$dport}"
    validate_port "$dport"
    duser="cpadmin_$(openssl rand -hex 2)"
    dpass=$(python3 -c 'import secrets, string; a=string.ascii_letters+string.digits+"!@#%^&*"; print("".join(secrets.choice(a) for _ in range(16)))')

    rm -f /etc/nginx/sites-enabled/default
    htpasswd -Bbc /etc/nginx/.cp-dash.htpasswd "$duser" "$dpass"
    chmod 0640 /etc/nginx/.cp-dash.htpasswd
    chgrp www-data /etc/nginx/.cp-dash.htpasswd

    cat > /etc/nginx/conf.d/cp-ratelimit.conf <<'RL'
limit_req_zone $binary_remote_addr zone=cp_dash:10m rate=10r/s;
RL

    cat > /etc/nginx/sites-available/cp-dashboard <<NGX
server {
    listen $dport ssl http2;
    listen [::]:$dport ssl http2;
    server_name $domain;

    ssl_certificate /etc/letsencrypt/live/$domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$domain/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

    add_header X-Frame-Options DENY always;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy no-referrer always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:;" always;

    auth_basic "CP-Tunnel Dashboard";
    auth_basic_user_file /etc/nginx/.cp-dash.htpasswd;

    location / {
        limit_req zone=cp_dash burst=20 nodelay;
        proxy_pass http://127.0.0.1:19088;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
NGX
    ln -sf /etc/nginx/sites-available/cp-dashboard /etc/nginx/sites-enabled/cp-dashboard
    nginx -t
    systemctl enable --now nginx
    systemctl reload nginx

    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    printf '#!/bin/sh\nsystemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/nginx.sh
    chmod +x /etc/letsencrypt/renewal-hooks/deploy/nginx.sh

    read -rp "Iran server IP for live stats on dashboard (optional, Enter to skip): " ir_ip
    if [[ -n "$ir_ip" ]]; then
        read -rp "Iran SSH username [root]: " ir_user
        ir_user="${ir_user:-root}"
        test -f /etc/cp-tunnel/iran_stats_ed25519 || ssh-keygen -t ed25519 -N '' -f /etc/cp-tunnel/iran_stats_ed25519 >/dev/null
        cat > /etc/cp-tunnel/iran_monitor.json <<JSON
{
  "host": "$ir_ip",
  "user": "$ir_user",
  "port": 22,
  "key": "/etc/cp-tunnel/iran_stats_ed25519"
}
JSON
        chmod 0600 /etc/cp-tunnel/iran_monitor.json
        echo "Add this forced-command line to $ir_user@$ir_ip:~/.ssh/authorized_keys:"
        echo "command=\"sudo -n /usr/local/bin/cptunnel status\",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty $(cat /etc/cp-tunnel/iran_stats_ed25519.pub)"
    fi

    echo "=== Public Web Dashboard Ready ==="
    echo "URL      : https://$domain:$dport"
    echo "Username : $duser"
    echo "Password : $dpass"
    echo "Change password anytime: sudo htpasswd -B /etc/nginx/.cp-dash.htpasswd $duser"
}

echo "=== CP-Tunnel Auto Installer ==="
echo "1) Initialize new pair (generate upload/ & exit/ with random ports)"
echo "2) Install Exit (Foreign) node from ./exit folder"
echo "3) Install Upload (Iran) node from ./upload folder"
echo "4) Install / Update only cp-mgr management script"
read -rp "Select option [1-4]: " choice

case "$choice" in
    1)
        read -rp "Iran domain (e.g. irtn.example.com): " up_dom; validate_domain "$up_dom"
        read -rp "Foreign domain (e.g. skytun.example.com): " dn_dom; validate_domain "$dn_dom"
        p_up=$(pick_random_port)
        p_dn=$(pick_random_port)
        p_bh=$(pick_random_port)
        read -rp "Upload port [$p_up]: " in_up; p_up="${in_up:-$p_up}"; validate_port "$p_up"
        read -rp "Download port [$p_dn]: " in_dn; p_dn="${in_dn:-$p_dn}"; validate_port "$p_dn"
        read -rp "Backhaul port [$p_bh]: " in_bh; p_bh="${in_bh:-$p_bh}"; validate_port "$p_bh"
        bin_dir=$(download_verified_release)
        "$bin_dir/cptunnel" init \
            --upload "$up_dom:$p_up" \
            --download "$dn_dom:$p_dn" \
            --backhaul "$dn_dom:$p_bh" \
            --out ./cp-deployment
        echo "Created ./cp-deployment/upload and ./cp-deployment/exit"
        echo "Upload port: $p_up | Download port: $p_dn | Backhaul port: $p_bh"
        ;;
    2|3)
        role_dir=$([[ "$choice" == "2" ]] && echo "./cp-deployment/exit" || echo "./cp-deployment/upload")
        read -rp "Path to role folder [$role_dir]: " in_dir
        role_dir="${in_dir:-$role_dir}"
        read -rp "Domain for this server (to issue/use Let's Encrypt cert): " dom
        validate_domain "$dom"
        issue_cert_if_needed "$dom"
        bin_dir=$(download_verified_release)
        bash "$bin_dir/install.sh" "$role_dir" "/etc/letsencrypt/live/$dom/fullchain.pem" "/etc/letsencrypt/live/$dom/privkey.pem"
        mkdir -p /etc/systemd/system/cp-tunnel.service.d
        printf '[Service]\nEnvironment=GOMAXPROCS=4\n' > /etc/systemd/system/cp-tunnel.service.d/override.conf
        if [[ "$choice" == "3" && -f /etc/cp-tunnel/node.json ]]; then
            python3 - <<'PY'
import json, os, tempfile
p = "/etc/cp-tunnel/node.json"
with open(p, "r", encoding="utf-8") as f:
    cfg = json.load(f)
cfg["BackhaulMaxAgeSeconds"] = 120
fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir="/etc/cp-tunnel")
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
os.chmod(tmp, 0o640)
os.replace(tmp, p)
PY
            chown root:cptunnel /etc/cp-tunnel/node.json
        fi
        systemctl daemon-reload
        systemctl restart cp-tunnel
        install_mgr
        if [[ "$choice" == "2" ]]; then
            echo ""
            echo "Web Dashboard Mode:"
            echo "1) Local only (127.0.0.1:19080 via SSH tunnel)"
            echo "2) Public HTTPS on $dom (nginx + SSL + random password)"
            read -rp "Select [1-2] (default 1): " wchoice
            if [[ "${wchoice:-1}" == "2" ]]; then
                setup_public_dashboard "$dom"
            fi
        fi
        ;;
    4)
        install_mgr
        ;;
    *)
        echo "Invalid choice." >&2
        exit 1
        ;;
esac
