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
    mkdir -p /etc/caddy /etc/naive /var/www/html /var/log/caddy
    touch /var/log/caddy/naive.log
    chmod 600 /var/log/caddy/naive.log

    if [[ ! -f /var/www/html/index.html ]]; then
        echo "<h1>Welcome to Cloud Service</h1>" > /var/www/html/index.html
    fi

    grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    grep -q "net.ipv4.tcp_congestion_control=bbr" /etc/sysctl.conf || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1 || true

    systemctl disable --now naive-caddy 2>/dev/null || true
}

install_caddy_naive() {
    ARCH=$(uname -m)
    if [[ "$ARCH" == "x86_64" ]]; then
        echo -e "${CYAN}Downloading Caddy with NaïveProxy forwardproxy...${NC}"
        curl -fsSL https://github.com/klzgrad/forwardproxy/releases/latest/download/caddy-forwardproxy-naive.tar.xz -o /tmp/caddy.tar.xz
        tar -xf /tmp/caddy.tar.xz -C /tmp
        mv -f /tmp/caddy-forwardproxy-naive/caddy /usr/bin/caddy
        chmod +x /usr/bin/caddy
        rm -rf /tmp/caddy.tar.xz /tmp/caddy-forwardproxy-naive
    else
        echo -e "${RED}Unsupported architecture for prebuilt binary: $ARCH${NC}"
        exit 1
    fi
}

write_bridge_script() {
    local api_host="$1"
    local api_key="$2"
    local node_ids_clean="$3"
    local domain="$4"

cat << 'PYEOF' > /etc/naive/xmplus_bridge.py
# -*- coding: utf-8 -*-
import os
import re
import json
import time
import threading
import subprocess
import urllib.request

API_HOST        = "__API_HOST__"
API_KEY         = "__API_KEY__"
NODE_IDS        = [__NODE_IDS__]
DOMAIN          = "__DOMAIN__"
CADDYFILE       = "/etc/caddy/Caddyfile"
LOG_FILE        = "/var/log/caddy/naive.log"

SYNC_INTERVAL   = 60
REPORT_INTERVAL = 30
ONLINE_TTL      = 120

RE_USER_ID = re.compile(r"^u(\d+)$")

_state_lock      = threading.Lock()
_user_to_node    = {}
_pending_traffic = {}
_recent_online   = {}
_allowed_ports   = set()

def fetch_json(url, data=None):
    headers = {"User-Agent": "XMPlus-Naive/1.1"}
    body = None
    method = "GET"
    if data is not None:
        body = json.dumps(data).encode("utf-8")
        headers["Content-Type"] = "application/json"
        method = "POST"

    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=15) as resp:
        raw = resp.read().decode("utf-8", errors="ignore").strip()
        if not raw:
            return {}
        try:
            return json.loads(raw)
        except Exception:
            return {"raw": raw}

def fetch_users_for_nodes():
    auth_lines = []
    seen = set()
    new_user_map = {}
    listen_port = 443

    for nid in NODE_IDS:
        try:
            srv_url = f"{API_HOST}/api/v2/query/server/{nid}?key={API_KEY}"
            usr_url = f"{API_HOST}/api/v2/query/users/{nid}?key={API_KEY}"

            srv = fetch_json(srv_url).get("server", {})
            if srv.get("listeningport"):
                listen_port = int(srv.get("listeningport"))

            users = fetch_json(usr_url).get("users", [])
            count = 0
            for u in users:
                uuid = str(u.get("uuid") or "").strip()
                uid_raw = str(u.get("id") or "").strip()
                if not uuid or not uid_raw.isdigit():
                    continue
                uid = int(uid_raw)
                if uid not in seen:
                    auth_lines.append(f"    basic_auth u{uid} {uuid}")
                    seen.add(uid)
                    new_user_map[uid] = nid
                    count += 1

            print(f"[Node {nid}] Synced {count} users (port={listen_port})", flush=True)
        except Exception as e:
            print(f"[Node {nid} Sync Error] {e}", flush=True)

    return auth_lines, new_user_map, listen_port

def sync_caddy():
    auth_lines, new_user_map, port = fetch_users_for_nodes()
    if not auth_lines:
        return

    with _state_lock:
        _user_to_node.clear()
        _user_to_node.update(new_user_map)

    auth_block = "\n".join(auth_lines)
    tls_line = ""
    cert_path = f"/etc/letsencrypt/live/{DOMAIN}/fullchain.pem"
    key_path = f"/etc/letsencrypt/live/{DOMAIN}/privkey.pem"
    if os.path.isfile(cert_path) and os.path.isfile(key_path):
        tls_line = f"  tls {cert_path} {key_path}\n"

    caddy_cfg = (
        "{\n"
        "  order forward_proxy before file_server\n"
        "}\n"
        f":{port}, {DOMAIN} {{\n"
        "  log {\n"
        f"    output file {LOG_FILE} {{\n"
        "      roll_size 10mb\n"
        "      roll_keep 2\n"
        "    }\n"
        "    format json\n"
        "  }\n"
        f"{tls_line}"
        "  forward_proxy {\n"
        f"{auth_block}\n"
        "    hide_ip\n"
        "    hide_via\n"
        "    probe_resistance\n"
        "  }\n"
        "  file_server {\n"
        "    root /var/www/html\n"
        "  }\n"
        "}\n"
    )

    if port not in _allowed_ports:
        subprocess.run(["ufw", "allow", f"{port}/tcp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        subprocess.run(["ufw", "allow", f"{port}/udp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        _allowed_ports.add(port)

    existing = ""
    if os.path.isfile(CADDYFILE):
        with open(CADDYFILE, "r", encoding="utf-8", errors="ignore") as f:
            existing = f.read()

    if existing == caddy_cfg:
        return

    tmp_cfg = CADDYFILE + ".tmp"
    with open(tmp_cfg, "w", encoding="utf-8") as f:
        f.write(caddy_cfg)

    check = subprocess.run(
        ["caddy", "validate", "--config", tmp_cfg, "--adapter", "caddyfile"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True
    )
    if check.returncode != 0:
        print(f"[Bridge] Caddy validate failed: {check.stderr.strip() or check.stdout.strip()}", flush=True)
        try:
            os.remove(tmp_cfg)
        except OSError:
            pass
        return

    os.replace(tmp_cfg, CADDYFILE)
    active = subprocess.run(["systemctl", "is-active", "--quiet", "naive-server"]).returncode == 0
    action = "reload" if active else "restart"
    subprocess.run(["systemctl", action, "naive-server"], check=False)
    print(f"[Bridge] Updated Caddyfile ({len(auth_lines)} users) and ran {action}.", flush=True)

def process_log_line(line):
    line = line.strip()
    if not line:
        return
    try:
        entry = json.loads(line)
    except Exception:
        return

    if entry.get("msg") != "handled request":
        return

    uid_str = str(entry.get("user_id") or "").strip()
    m = RE_USER_ID.match(uid_str)
    if not m:
        return
    uid = int(m.group(1))

    up = int(entry.get("bytes_read") or 0)
    down = int(entry.get("size") or 0)

    req = entry.get("request") or {}
    ip = str(req.get("client_ip") or req.get("remote_ip") or "").strip()
    if ip.startswith("::ffff:"):
        ip = ip[7:]

    now = time.time()
    with _state_lock:
        nid = _user_to_node.get(uid)
        if nid is None and len(NODE_IDS) == 1:
            nid = NODE_IDS[0]
        if nid is None:
            return
        if up > 0 or down > 0:
            cur_u, cur_d = _pending_traffic.get((nid, uid), (0, 0))
            _pending_traffic[(nid, uid)] = (cur_u + up, cur_d + down)
        if ip:
            _recent_online[(nid, uid, ip)] = now

def tail_caddy_log():
    while not os.path.exists(LOG_FILE):
        time.sleep(1)

    f = open(LOG_FILE, "r", encoding="utf-8", errors="ignore")
    current_ino = os.fstat(f.fileno()).st_ino
    f.seek(0, os.SEEK_END)
    buf = ""

    while True:
        chunk = f.readline()
        if chunk:
            if not chunk.endswith("\n"):
                buf += chunk
                time.sleep(0.1)
                continue
            line = buf + chunk
            buf = ""
            process_log_line(line)
            continue

        try:
            st = os.stat(LOG_FILE)
            if st.st_ino != current_ino or st.st_size < f.tell():
                for rem in f:
                    process_log_line(buf + rem)
                    buf = ""
                f.close()
                f = open(LOG_FILE, "r", encoding="utf-8", errors="ignore")
                current_ino = os.fstat(f.fileno()).st_ino
                buf = ""
                continue
        except FileNotFoundError:
            pass

        time.sleep(0.5)

def flush_reports():
    now = time.time()
    with _state_lock:
        traffic_snap = dict(_pending_traffic)
        _pending_traffic.clear()
        expired = [k for k, ts in _recent_online.items() if now - ts > ONLINE_TTL]
        for k in expired:
            del _recent_online[k]
        online_snap = list(_recent_online.keys())

    online_by_node = {}
    for nid, uid, ip in online_snap:
        online_by_node.setdefault(nid, []).append({"userid": uid, "ip": ip})

    for nid, opayload in online_by_node.items():
        try:
            fetch_json(f"{API_HOST}/api/v2/query/users/online/{nid}?key={API_KEY}", data={"data": opayload})
            print(f"[Node {nid}] Online IPs reported ({len(opayload)}).", flush=True)
        except Exception as e:
            print(f"[Node {nid} Online Error] {e}", flush=True)

    if not traffic_snap:
        return

    by_node = {}
    for (nid, uid), (u, d) in traffic_snap.items():
        if u > 0 or d > 0:
            by_node.setdefault(nid, []).append({"userid": uid, "u": u, "d": d})

    for nid, payload in by_node.items():
        try:
            fetch_json(f"{API_HOST}/api/v2/query/users/traffic/{nid}?key={API_KEY}", data={"data": payload})
            print(f"[Node {nid}] Traffic reported for {len(payload)} users.", flush=True)
        except Exception as e:
            with _state_lock:
                for item in payload:
                    key = (nid, item["userid"])
                    cu, cd = _pending_traffic.get(key, (0, 0))
                    _pending_traffic[key] = (cu + item["u"], cd + item["d"])
            print(f"[Node {nid} Traffic Error] {e}", flush=True)

def report_loop():
    while True:
        time.sleep(REPORT_INTERVAL)
        try:
            flush_reports()
        except Exception as e:
            print(f"[Report Loop Error] {e}", flush=True)

if __name__ == "__main__":
    sync_caddy()
    threading.Thread(target=tail_caddy_log, daemon=True).start()
    threading.Thread(target=report_loop, daemon=True).start()
    while True:
        time.sleep(SYNC_INTERVAL)
        try:
            sync_caddy()
        except Exception as e:
            print(f"[Sync Loop Error] {e}", flush=True)
PYEOF

python3 - "$api_host" "$api_key" "$node_ids_clean" "$domain" << 'PATCH'
import sys, json
p = "/etc/naive/xmplus_bridge.py"
s = open(p, "r", encoding="utf-8").read()
ids_str = ", ".join(x.strip() for x in sys.argv[3].split(",") if x.strip().isdigit())
s = s.replace('"__API_HOST__"', json.dumps(sys.argv[1].strip()))
s = s.replace('"__API_KEY__"', json.dumps(sys.argv[2].strip()))
s = s.replace('[__NODE_IDS__]', f"[{ids_str}]")
s = s.replace('"__DOMAIN__"', json.dumps(sys.argv[4].strip()))
open(p, "w", encoding="utf-8").write(s)
PATCH
}

write_systemd_units() {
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
    python3 - << 'PY' 2>/dev/null
import re
try:
    s = open("/etc/naive/xmplus_bridge.py", "r", encoding="utf-8").read()
    m = re.search(r"NODE_IDS\s*=\s*\[([^\]]+)\]", s)
    d = re.search(r'DOMAIN\s*=\s*["\']([^"\']+)["\']', s)
    nodes = m.group(1).strip() if m else "None"
    dom = d.group(1).strip() if d else "None"
    print(f"Nodes: {nodes} | Domain: {dom}")
except Exception:
    print("Not Configured")
PY
}

while true; do
    clear
    echo -e "${CYAN}=========================================${NC}"
    echo -e "${CYAN}   NaïveProxy + XMPlus Multi-Node v1.1   ${NC}"
    echo -e "${CYAN}=========================================${NC}"
    echo -e " Caddy (Naive)  : $(get_status naive-server)"
    echo -e " XMPlus Bridge  : $(get_status naive-xmplus-bridge)"
    echo -e " Config         : ${YELLOW}$(get_node_info)${NC}"
    echo -e "${CYAN}-----------------------------------------${NC}"
    echo -e " 1) Start Services"
    echo -e " 2) Stop Services"
    echo -e " 3) Restart Services"
    echo -e " 4) Live Bridge Logs (Sync/Traffic/Online)"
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
            echo -e "${CYAN}Updating Caddy-Naive, Bridge & Manager...${NC}"
            curl -fsSL "$REPO_RAW" -o /tmp/naive_update.sh
            bash /tmp/naive_update.sh --update-only
            rm -f /tmp/naive_update.sh
            systemctl restart naive-xmplus-bridge naive-server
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
                rm -rf /etc/naive /etc/caddy /var/log/caddy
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
    if [[ -f /etc/naive/xmplus_bridge.py ]]; then
        read -r EX_HOST EX_KEY EX_IDS EX_DOM < <(python3 - << 'PY'
import re
try:
    s = open("/etc/naive/xmplus_bridge.py", "r", encoding="utf-8").read()
    h = re.search(r'API_HOST\s*=\s*["\']([^"\']+)["\']', s)
    k = re.search(r'API_KEY\s*=\s*["\']([^"\']+)["\']', s)
    n = re.search(r'NODE_IDS\s*=\s*\[([^\]]*)\]', s)
    d = re.search(r'DOMAIN\s*=\s*["\']([^"\']+)["\']', s)
    ids = (n.group(1) if n else "").replace(" ", "")
    print(f"{h.group(1) if h else ''} {k.group(1) if k else ''} {ids} {d.group(1) if d else ''}")
except Exception:
    print("")
PY
)
        if [[ -n "$EX_HOST" && -n "$EX_KEY" && -n "$EX_IDS" && -n "$EX_DOM" ]]; then
            write_bridge_script "$EX_HOST" "$EX_KEY" "$EX_IDS" "$EX_DOM"
            echo -e "${GREEN}Bridge updated to v1.1 (existing config preserved).${NC}"
        else
            echo -e "${YELLOW}Could not auto-read existing config; xmplus_bridge.py left unchanged.${NC}"
        fi
    fi
    write_systemd_units
    install_manager_script
    systemctl daemon-reload
    exit 0
fi

echo -e "${CYAN}=== NaïveProxy + XMPlus Multi-Node Installer (v1.1) ===${NC}"
read -p "Enter XMPlus API Host (e.g. https://panel.gameping.top): " API_HOST
read -p "Enter XMPlus API Key: " API_KEY
read -p "Enter Node IDs separated by comma (e.g. 46): " NODE_IDS_INPUT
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

write_bridge_script "$API_HOST" "$API_KEY" "$NODE_IDS_CLEAN" "$DOMAIN"
write_systemd_units
install_manager_script

systemctl daemon-reload
systemctl enable --now naive-xmplus-bridge
systemctl enable --now naive-server
sleep 3

echo -e "${GREEN}NaïveProxy v1.1 installation complete! Type 'nv' to open the manager.${NC}"
