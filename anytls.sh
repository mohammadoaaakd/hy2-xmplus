#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

REPO_RAW="https://raw.githubusercontent.com/mohammadoaaakd/hy2-xmplus/main/anytls.sh"

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Please run as root!${NC}"
   exit 1
fi

setup_env() {
    mkdir -p /etc/anytls
    # اگر گواهی قبلاً برای دامنه گرفته شده بود یا وجود نداشت
    if [[ ! -f /etc/anytls/server.crt ]]; then
        if [[ -f /etc/letsencrypt/live/sds.hostdlls.ir/fullchain.pem ]]; then
            cp /etc/letsencrypt/live/sds.hostdlls.ir/fullchain.pem /etc/anytls/server.crt
            cp /etc/letsencrypt/live/sds.hostdlls.ir/privkey.pem /etc/anytls/server.key
        else
            openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
                -keyout /etc/anytls/server.key -out /etc/anytls/server.crt \
                -subj "/CN=bing.com" -days 3650 2>/dev/null
        fi
        chmod 644 /etc/anytls/server.crt
        chmod 600 /etc/anytls/server.key
    fi

    grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    grep -q "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1 || true
}

install_manager_script() {
cat << 'EOF' > /usr/local/bin/at
#!/bin/bash
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'
REPO_RAW="https://raw.githubusercontent.com/mohammadoaaakd/hy2-xmplus/main/anytls.sh"

get_status() {
    if systemctl is-active --quiet "$1"; then
        echo -e "${GREEN}Active${NC}"
    else
        echo -e "${RED}Stopped${NC}"
    fi
}

get_ssl_cn() {
    if [[ -f /etc/anytls/server.crt ]]; then
        CN=$(openssl x509 -in /etc/anytls/server.crt -noout -subject 2>/dev/null | sed -n 's/.*CN *= *\([^,\/]*\).*/\1/p')
        echo -e "${CYAN}${CN:-Unknown}${NC}"
    else
        echo -e "${RED}Not Found${NC}"
    fi
}

while true; do
    clear
    echo -e "${CYAN}=========================================${NC}"
    echo -e "${CYAN}     AnyTLS + XMPlus Multi-Node v1.0     ${NC}"
    echo -e "${CYAN}=========================================${NC}"
    echo -e " AnyTLS (sing-box) : $(get_status anytls-singbox)"
    echo -e " XMPlus Bridge     : $(get_status anytls-xmplus-bridge)"
    echo -e " SSL Cert (CN)     : $(get_ssl_cn)"
    echo -e "${CYAN}-----------------------------------------${NC}"
    echo -e " 1) Start Services"
    echo -e " 2) Stop Services"
    echo -e " 3) Restart Services"
    echo -e " 4) Live Bridge Logs (Sync & Users)"
    echo -e " 5) Live AnyTLS (sing-box) Logs"
    echo -e " 6) Auto Install SSL (Let's Encrypt)"
    echo -e " 7) Edit xmplus_bridge.py (Add/Edit Nodes)"
    echo -e " 8) Update sing-box Core & Manager Script"
    echo -e " 9) Uninstall Completely (Delete All)"
    echo -e " 0) Exit"
    echo -e "${CYAN}=========================================${NC}"
    read -p "Select an option [0-9]: " opt

    case $opt in
        1)
            systemctl start anytls-xmplus-bridge anytls-singbox
            echo -e "${GREEN}Services started.${NC}"
            sleep 1
            ;;
        2)
            systemctl stop anytls-singbox anytls-xmplus-bridge
            echo -e "${YELLOW}Services stopped.${NC}"
            sleep 1
            ;;
        3)
            systemctl restart anytls-xmplus-bridge
            sleep 2
            systemctl restart anytls-singbox
            echo -e "${GREEN}Services restarted.${NC}"
            sleep 1
            ;;
        4)
            journalctl -u anytls-xmplus-bridge -f -n 30
            ;;
        5)
            journalctl -u anytls-singbox -f -n 30
            ;;
        6)
            read -p "Enter your domain (e.g. sds.hostdlls.ir): " DOMAIN
            if [[ -z "$DOMAIN" ]]; then continue; fi
            apt-get update -qq && apt-get install -y -qq certbot
            ufw allow 80/tcp >/dev/null 2>&1 || true
            certbot certonly --standalone -d "$DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email
            if [[ -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]]; then
                cp "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" /etc/anytls/server.crt
                cp "/etc/letsencrypt/live/$DOMAIN/privkey.pem" /etc/anytls/server.key
                chmod 644 /etc/anytls/server.crt
                chmod 600 /etc/anytls/server.key

                mkdir -p /etc/letsencrypt/renewal-hooks/deploy
                cat << HOOK > /etc/letsencrypt/renewal-hooks/deploy/anytls-copy.sh
#!/bin/bash
cp "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" /etc/anytls/server.crt
cp "/etc/letsencrypt/live/$DOMAIN/privkey.pem" /etc/anytls/server.key
chmod 644 /etc/anytls/server.crt
chmod 600 /etc/anytls/server.key
systemctl restart anytls-singbox 2>/dev/null || true
HOOK
                chmod +x /etc/letsencrypt/renewal-hooks/deploy/anytls-copy.sh
                systemctl restart anytls-singbox 2>/dev/null || true
                echo -e "${GREEN}SSL installed and auto-renew hook configured for $DOMAIN!${NC}"
            else
                echo -e "${RED}Failed to obtain SSL certificate! Check port 80 and DNS.${NC}"
            fi
            read -p "Press Enter to continue..."
            ;;
        7)
            nano /etc/anytls/xmplus_bridge.py
            systemctl restart anytls-xmplus-bridge
            sleep 2
            echo -e "${GREEN}Bridge restarted.${NC}"
            sleep 1
            ;;
        8)
            echo -e "${CYAN}Updating sing-box Core...${NC}"
            bash <(curl -fsSL https://sing-box.app/install.sh)
            echo -e "${CYAN}Updating at Manager Script...${NC}"
            curl -fsSL "$REPO_RAW" -o /tmp/anytls_update.sh
            bash /tmp/anytls_update.sh --update-only
            rm -f /tmp/anytls_update.sh
            systemctl restart anytls-xmplus-bridge anytls-singbox
            echo -e "${GREEN}Update completed!${NC}"
            read -p "Press Enter to continue..."
            exec /usr/local/bin/at
            ;;
        9)
            read -p "Are you sure you want to completely remove AnyTLS & Bridge? (y/N): " confirm
            if [[ "$confirm" =~ ^[Yy]$ ]]; then
                systemctl stop anytls-singbox anytls-xmplus-bridge 2>/dev/null || true
                systemctl disable anytls-singbox anytls-xmplus-bridge 2>/dev/null || true
                rm -f /etc/systemd/system/anytls-xmplus-bridge.service
                rm -f /etc/systemd/system/anytls-singbox.service
                rm -rf /etc/anytls
                rm -f /usr/local/bin/at
                rm -f /etc/letsencrypt/renewal-hooks/deploy/anytls-copy.sh
                systemctl daemon-reload
                echo -e "${GREEN}Uninstalled completely!${NC}"
                exit 0
            fi
            ;;
        0)
            exit 0
            ;;
        *)
            echo -e "${RED}Invalid option!${NC}"
            sleep 1
            ;;
    esac
done
EOF
chmod +x /usr/local/bin/at
}

if [[ "$1" == "--update-only" ]]; then
    setup_env
    install_manager_script
    exit 0
fi

echo -e "${CYAN}=== AnyTLS + XMPlus Multi-Node Installer (v1.0) ===${NC}"
read -p "Enter XMPlus API Host (e.g. https://panel.gameping.top): " API_HOST
read -p "Enter XMPlus API Key: " API_KEY
read -p "Enter Node IDs separated by comma (e.g. 99): " NODE_IDS_INPUT
NODE_IDS_CLEAN=$(echo "$NODE_IDS_INPUT" | tr -d ' ')

apt-get update -qq
apt-get install -y -qq curl python3 openssl ufw

if ! command -v sing-box >/dev/null 2>&1; then
    echo -e "${CYAN}Installing sing-box Core...${NC}"
    bash <(curl -fsSL https://sing-box.app/install.sh)
fi

setup_env

# متوقف کردن سرویس تستی قبلی اگر وجود دارد
systemctl disable --now anytls 2>/dev/null || true

cat << EOF > /etc/anytls/xmplus_bridge.py
import json
import time
import hashlib
import subprocess
import urllib.request

API_HOST     = "${API_HOST}"
API_KEY      = "${API_KEY}"
NODE_IDS     = [${NODE_IDS_CLEAN}]
CONFIG_PATH  = "/etc/anytls/config.json"

last_hash = ""

def fetch_node_and_users(nid):
    srv_url = f"{API_HOST}/api/v2/query/server/{nid}?key={API_KEY}"
    usr_url = f"{API_HOST}/api/v2/query/users/{nid}?key={API_KEY}"
    req_s = urllib.request.Request(srv_url, headers={"User-Agent": "XMPlus-AnyTLS/1.0"})
    req_u = urllib.request.Request(usr_url, headers={"User-Agent": "XMPlus-AnyTLS/1.0"})

    with urllib.request.urlopen(req_s, timeout=10) as rs:
        srv = json.loads(rs.read().decode()).get("server", {})
    with urllib.request.urlopen(req_u, timeout=10) as ru:
        users = json.loads(ru.read().decode()).get("users", [])

    listen_port = int(srv.get("listeningport") or 8443)
    sec = srv.get("securitySettings") or {}
    snames = sec.get("serverNames") or []
    sni = snames[0] if snames else (sec.get("serverName") or "bing.com")

    sb_users = []
    for u in users:
        uuid = u.get("uuid")
        uid = u.get("id")
        if uuid and uid is not None:
            sb_users.append({"name": str(uid), "password": str(uuid)})

    return {
        "type": "anytls",
        "tag": f"anytls-{nid}",
        "listen": "::",
        "listen_port": listen_port,
        "users": sb_users,
        "tls": {
            "enabled": True,
            "server_name": sni,
            "certificate_path": "/etc/anytls/server.crt",
            "key_path": "/etc/anytls/server.key"
        }
    }, listen_port

def sync_all():
    global last_hash
    inbounds = []
    ports = []
    for nid in NODE_IDS:
        try:
            inb, port = fetch_node_and_users(nid)
            inbounds.append(inb)
            ports.append(port)
            print(f"[Node {nid}] Synced port={port}, users={len(inb['users'])}", flush=True)
        except Exception as e:
            print(f"[Node {nid} Sync Error] {e}", flush=True)

    if not inbounds:
        return

    cfg = {
        "log": {"level": "info", "timestamp": True},
        "inbounds": inbounds,
        "outbounds": [{"type": "direct", "tag": "direct"}]
    }
    raw = json.dumps(cfg, indent=2, sort_keys=True)
    h = hashlib.sha256(raw.encode()).hexdigest()

    if h != last_hash:
        with open(CONFIG_PATH, "w") as f:
            f.write(raw)
        for p in ports:
            subprocess.run(["ufw", "allow", f"{p}/tcp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        subprocess.run(["systemctl", "restart", "anytls-singbox"], check=False)
        last_hash = h
        print("[Bridge] Updated sing-box config and restarted service.", flush=True)

if __name__ == "__main__":
    while True:
        sync_all()
        time.sleep(60)
EOF

cat << 'EOF' > /etc/systemd/system/anytls-singbox.service
[Unit]
Description=AnyTLS Service (sing-box for XMPlus)
After=network.target nss-lookup.target

[Service]
Type=simple
ExecStart=/usr/bin/sing-box run -c /etc/anytls/config.json
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

cat << 'EOF' > /etc/systemd/system/anytls-xmplus-bridge.service
[Unit]
Description=XMPlus Bridge for AnyTLS
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/bin/python3 /etc/anytls/xmplus_bridge.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

install_manager_script
systemctl daemon-reload
systemctl enable --now anytls-xmplus-bridge
systemctl enable --now anytls-singbox
sleep 3

echo -e "${GREEN}AnyTLS Installation complete! Type 'at' to open the manager.${NC}"
