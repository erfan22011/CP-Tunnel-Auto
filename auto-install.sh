#!/usr/bin/env bash
set -euo pipefail

# CP-Tunnel Automated Installer & Manager Setup
# Wraps verified CP-Tunnel v1.0.2 binaries + Ubuntu 22.04 systemd fix + certbot + cp-mgr

REPO_UPSTREAM="erfan22011/CP-Tunnel-Auto"
VERSION="v1.0.2"
FINGERPRINT="3cc3ca28c9931e499ceb2d5f4a8166a7203e96d7d14431c8377823d57f3bfa10"
MGR_RAW_URL="https://raw.githubusercontent.com/erfan22011/CP-Tunnel-Auto/main/cp-manager.sh"

[[ $(id -u) -eq 0 ]] || { echo "Please run as root (sudo bash auto-install.sh)"; exit 1; }

install_mgr() {
    local script_dir
    script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$script_dir/cp-manager.sh" ]]; then
        install -m 0755 "$script_dir/cp-manager.sh" /usr/local/bin/cp-mgr
    else
        curl -fsSL "$MGR_RAW_URL" -o /usr/local/bin/cp-mgr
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
    base="https://github.com/$REPO_UPSTREAM/releases/download/$VERSION"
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

echo "=== CP-Tunnel Auto Installer ==="
echo "1) Initialize new pair (generate upload/ & exit/ with random ports)"
echo "2) Install Exit (Foreign) node from ./exit folder"
echo "3) Install Upload (Iran) node from ./upload folder"
echo "4) Install / Update only cp-mgr management script"
read -rp "Select option [1-4]: " choice

case "$choice" in
    1)
        read -rp "Iran domain (e.g. irtn.example.com): " up_dom
        read -rp "Foreign domain (e.g. skytun.example.com): " dn_dom
        p_up=$(pick_random_port)
        p_dn=$(pick_random_port)
        p_bh=$(pick_random_port)
        read -rp "Upload port [$p_up]: " in_up; p_up="${in_up:-$p_up}"
        read -rp "Download port [$p_dn]: " in_dn; p_dn="${in_dn:-$p_dn}"
        read -rp "Backhaul port [$p_bh]: " in_bh; p_bh="${in_bh:-$p_bh}"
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
        issue_cert_if_needed "$dom"
        bin_dir=$(download_verified_release)
        bash "$bin_dir/install.sh" "$role_dir" "/etc/letsencrypt/live/$dom/fullchain.pem" "/etc/letsencrypt/live/$dom/privkey.pem"
        install_mgr
        ;;
    4)
        install_mgr
        ;;
    *)
        echo "Invalid choice." >&2
        exit 1
        ;;
esac
