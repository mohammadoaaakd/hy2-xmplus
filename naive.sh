#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

REPO_RAW="https://raw.githubusercontent.com/mohammadoaaakd/hy2-xmplus/main/naive.sh"

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Please run as root!${NC}"
   exit 1
fi

setup_naive_env() {
    mkdir -p /etc/caddy /etc/naive /var/www/html
    if [[ ! -f /var/www/html/index.html ]]; then
        echo "<h1>Welcome to Cloud Service</h1>" > /var/www/html/index.html
    fi

    # بهینه‌سازی BBR و بافر شبکه
    grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    grep -q "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1 || true

    # متوقف کردن سرویس تستی قبلی اگر وجود دارد
    systemctl disable --now naive-caddy 2>/dev/null || true
}

install_caddy_naive() {
    ARCH=$(uname -m)
    if [[ "$ARCH" == "x86_64" ]]; then
        echo -e "${CYAN}Downloading Caddy with NaïveProxy forwardproxy...${NC}"
        curl -fsSL https://github.com/klzgrad/forwardproxy/releases/latest/download/caddy-forwardproxy-naive.tar.xz -o /tmp/caddy.tar.xz
        tar -xf /tmp/caddy.tar.xz -C /tmp
        mv /tmp/caddy-forwardproxy-naive/caddy /usr/bin/caddy
        chmod +x /usr/bin/caddy
        rm -rf /tmp/caddy.tar.xz /tmp/caddy-forwardproxy-naive
    else
        echo -e "${RED}Unsupported architecture for prebuilt binary: $ARCH${NC}"
        exit 1
    fi
}

install_manager_script() {
cat << 'EOF' > /usr/local/bin/nv
#!/bin/bash
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'
REPO_RAW="https://raw.githubusercontent.com/mohammadoaaakd/hy2-xmplus/main/naive.sh"

get_status() {
    if systemctl is-active --quiet "$1"; then
        echo -e "${GREEN}Active${NC}"
    else
        echo -e "${RED}Stopped${NC}"
    fi
}

get_node_info() {
    python3 -c '
import re
try:
    s = open("/etc/naive/xmplus_bridge.py").read()
    m = re.search(r"NODE_IDS\s*=\s*\[([^\]]+)\]", s)
    d = re.search(r"DOMAIN\s*=\s*\"([^\"]+)\"", s)
    print(f"Nodes: {m.group(1) if m else \"None\"} | Domain: {d.group(1) if d else \"None\"}")
except Exception:
    print("Not Configured")
' 2>/dev/null
}

while true; do
    clear
    echo -e "${CYAN}=========================================${NC}"
    echo -e "${CYAN}   NaïveProxy + XMPlus Multi-Node v1.0   ${NC}"
    echo -e "${CYAN}=========================================${NC}"
    echo -e " Caddy (Naive)  : $(get_status naive-server)"
    echo -e " XMPlus Bridge  : $(get_status naive-xmplus-bridge)"
    echo -e " Config         : ${YELLOW}$(get_node_info)${NC}"
    echo -e "${CYAN}-----------------------------------------${NC}"
    echo -e " 1) Start Services"
    echo -e " 2) Stop Services"
    echo -e " 3) Restart Services"
    echo -e " 4) Live Bridge Logs (Sync & Users)"
    echo -e " 5) Live Caddy (NaïveProxy) Logs"
    echo -e " 6) View Active Caddyfile"
    echo -e " 7) Edit xmplus_bridge.py (Domain/Nodes/Key)"
    echo -e " 8) Update Caddy-Naive Core & Manager Script"
    echo -e " 9) Uninstall Completely (Delete All)"
    echo -e " 0) Exit"
    echo -e "${CYAN}=========================================${NC}"
    read -p "Select an option [0-9]: " opt

    case $opt in
        1)
            systemctl start naive-xmplus-bridge naive-server
            echo -e "${GREEN}Services started.${NC}"
            sleep 1
            ;;
        2)
            systemctl stop naive-server naive-xmplus-bridge
            echo -e "${YELLOW}Services stopped.${NC}"
            sleep 1
            ;;
        3)
            systemctl restart naive-xmplus-bridge
            sleep 2
            systemctl restart naive-server
            echo -e "${GREEN}Services restarted.${NC}"
            sleep 1
            ;;
        4)
            journalctl -u naive-xmplus-bridge -f -n 30
            ;;
        5)
            journalctl -u naive-server -f -n 30
            ;;
        6)
            cat /etc/caddy/Caddyfile
            echo ""
            read -p "Press Enter to continue..."
            ;;
        7)
            nano /etc/naive/xmplus_bridge.py
            systemctl restart naive-xmplus-bridge
            sleep 2
            echo -e "${GREEN}Bridge restarted with updated config.${NC}"
            sleep 1
            ;;
        8)
            echo -e "${CYAN}Updating Caddy-Naive & Manager...${NC}"
            curl -fsSL "$REPO_RAW" -o /tmp/naive_update.sh
            bash /tmp/naive_update.sh --update-only
            rm -f /tmp/naive_update.sh
            systemctl restart naive-server naive-xmplus-bridge
            echo -e "${GREEN}Update completed!${NC}"
            read -p "Press Enter to continue..."
            exec /usr/local/bin/nv
            ;;
        9)
            read -p "Are you sure you want to completely remove NaïveProxy & Bridge? (y/N): " confirm
            if [[ "$confirm" =~ ^[Yy]$ ]]; then
                systemctl stop naive-server naive-xmplus-bridge 2>/dev/null || true
                systemctl disable naive-server naive-xmplus-bridge 2>/dev/null || true
                rm -f /etc/systemd/system/naive-xmplus-bridge.service
                rm -f /etc/systemd/system/naive-server.service
                rm -rf /etc/naive /etc/caddy
                rm -f /usr/local/bin/nv /usr/bin/caddy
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
chmod +x /usr/local/bin/nv
}

if [[ "$1" == "--update-only" ]]; then
    install_caddy_naive
    setup_naive_env
    install_manager_script
    exit 0
fi

echo -e "${CYAN}=== NaïveProxy + XMPlus Multi-Node Installer (v1.0) ===${NC}"
read -p "Enter XMPlus API Host (e.g. https://panel.gameping.top): " API_HOST
read -p "Enter XMPlus API Key: " API_KEY
read -p "Enter Node IDs separated by comma (e.g. 47): " NODE_IDS_INPUT
read -p "Enter your Domain (e.g. sds.hostdlls.ir): " DOMAIN

NODE_IDS_CLEAN=$(echo "$NODE_IDS_INPUT" | tr -d ' ')

apt-get update -qq
apt-get install -y -qq curl python3 openssl ufw tar xz-utils

if [[ ! -f /usr/bin/caddy ]]; then
    install_caddy_naive
fi

setup_naive_env

ufw allow 80/tcp >/dev/null 2>&1 || true
ufw allow 443/tcp >/dev/null 2>&1 || true
ufw allow 443/udp >/dev/null 2>&1 || true

cat << EOF > /etc/naive/xmplus_bridge.py
import json
import time
import hashlib
import subprocess
import urllib.request

API_HOST    = "${API_HOST}"
API_KEY     = "${API_KEY}"
NODE_IDS    = [${NODE_IDS_CLEAN}]
DOMAIN      = "${DOMAIN}"
CADDYFILE   = "/etc/caddy/Caddyfile"

last_hash = ""

def fetch_users_for_nodes():
    auth_lines = []
    seen = set()
    listen_port = 443

    for nid in NODE_IDS:
        try:
            srv_url = f"{API_HOST}/api/v2/query/server/{nid}?key={API_KEY}"
            usr_url = f"{API_HOST}/api/v2/query/users/{nid}?key={API_KEY}"
            req_s = urllib.request.Request(srv_url, headers={"User-Agent": "XMPlus-Naive/1.0"})
            req_u = urllib.request.Request(usr_url, headers={"User-Agent": "XMPlus-Naive/1.0"})

            with urllib.request.urlopen(req_s, timeout=10) as rs:
                srv = json.loads(rs.read().decode()).get("server", {})
                if srv.get("listeningport"):
                    listen_port = int(srv.get("listeningport"))

            with urllib.request.urlopen(req_u, timeout=10) as ru:
                users = json.loads(ru.read().decode()).get("users", [])

            count = 0
            for u in users:
                uuid = str(u.get("uuid") or "").strip()
                uid = str(u.get("id") or "").strip()
                if uuid and uid and (uid not in seen):
                    # یوزرنیم: آیدی کاربر در پنل | پسورد: UUID کاربر
                    auth_lines.append(f"    basic_auth u{uid} {uuid}")
                    seen.add(uid)
                    count += 1

            print(f"[Node {nid}] Synced {count} users (port={listen_port})", flush=True)
        except Exception as e:
            print(f"[Node {nid} Sync Error] {e}", flush=True)

    return auth_lines, listen_port

def sync_caddy():
    global last_hash
    auth_lines, port = fetch_users_for_nodes()
    if not auth_lines:
        return

    auth_block = "\n".join(auth_lines)
    tls_line = ""
    if subprocess.run(["test", "-f", f"/etc/letsencrypt/live/{DOMAIN}/fullchain.pem"]).returncode == 0:
        tls_line = f"  tls /etc/letsencrypt/live/{DOMAIN}/fullchain.pem /etc/letsencrypt/live/{DOMAIN}/privkey.pem\n"

    caddy_cfg = f"""{{
  order forward_proxy before file_server
}}
:{port}, {DOMAIN} {{
{tls_line}  forward_proxy {{
{auth_block}
    hide_ip
    hide_via
    probe_resistance
  }}
  file_server {{
    root /var/www/html
  }}
}}
"""
    h = hashlib.sha256(caddy_cfg.encode()).hexdigest()
    if h != last_hash:
        with open(CADDYFILE, "w") as f:
            f.write(caddy_cfg)
        subprocess.run(["ufw", "allow", f"{port}/tcp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        subprocess.run(["ufw", "allow", f"{port}/udp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

        if last_hash == "":
            subprocess.run(["systemctl", "restart", "naive-server"], check=False)
        else:
            subprocess.run(["systemctl", "reload", "naive-server"], check=False)

        last_hash = h
        print(f"[Bridge] Updated Caddyfile with {len(auth_lines)} users and reloaded Caddy.", flush=True)

if __name__ == "__main__":
    while True:
        sync_caddy()
        time.sleep(60)
EOF

cat << 'EOF' > /etc/systemd/system/naive-server.service
[Unit]
Description=NaïveProxy Caddy Server (XMPlus)
After=network.target nss-lookup.target

[Service]
Type=simple
ExecStart=/usr/bin/caddy run --config /etc/caddy/Caddyfile
ExecReload=/usr/bin/caddy reload --config /etc/caddy/Caddyfile
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

cat << 'EOF' > /etc/systemd/system/naive-xmplus-bridge.service
[Unit]
Description=XMPlus Bridge for NaïveProxy
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/bin/python3 /etc/naive/xmplus_bridge.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

install_manager_script
systemctl daemon-reload
systemctl enable --now naive-xmplus-bridge
systemctl enable --now naive-server
sleep 3

echo -e "${GREEN}NaïveProxy Installation complete! Type 'nv' to open the manager.${NC}"
