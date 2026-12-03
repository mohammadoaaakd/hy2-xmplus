#!/bin/bash
set -e

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root"
  exit 1
fi

echo "=================================================="
echo "    XMPlus Sub-Bridge Auto Installer (Sing-Box)   "
echo "=================================================="
read -p "Enter XMPlus Panel URL (e.g. https://panel.example.com): " PANEL_HOST
read -p "Enter XMPlus API Key: " API_KEY
read -p "Enter Purchased Subscription URL: " SUB_URL

PANEL_HOST="${PANEL_HOST%/}"

echo "[1/5] Installing dependencies & sing-box..."
apt-get update -qq
apt-get install -y -qq curl python3 jq ufw >/dev/null

if ! command -v sing-box >/dev/null 2>&1; then
  bash <(curl -fsSL https://sing-box.app/deb-install.sh)
fi

echo "[2/5] Creating directories & bridge script..."
mkdir -p /etc/xmplus-sub-bridge

cat << 'PYEOF' > /etc/xmplus-sub-bridge/bridge.py
import threading
import base64
import json
import os
import re
import subprocess
import time
import urllib.parse
import urllib.request

# ================= CONFIGURATION =================
PANEL_HOST = "__PANEL_HOST__"
API_KEY = "__API_KEY__"
SUB_URL = "__SUB_URL__"
# نگاشت Node ID پنل XMPlus به شماره ردیف سرور در ساب‌لینک (شروع از 0)
# مثال: نود 101 وصل به سرور اول ساب، نود 102 وصل به سرور دوم ساب
NODE_MAP      = {
    79: 0,
    97: 1,
}
SYNC_INTERVAL = 60
# =================================================

CONFIG_PATH = "/etc/xmplus-sub-bridge/config.json"
last_hash = ""

def fetch_json(url, data=None):
    req = urllib.request.Request(
        url,
        data=json.dumps(data).encode() if data is not None else None,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "XMPlus-SubBridge/1.0",
        },
        method="POST" if data is not None else "GET",
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.loads(resp.read().decode())

def fetch_sub_links(sub_url):
    req = urllib.request.Request(sub_url, headers={"User-Agent": "v2rayNG/1.8.5"})
    with urllib.request.urlopen(req, timeout=15) as resp:
        raw = resp.read().decode("utf-8", errors="ignore").strip()
    try:
        padded = raw + "=" * ((4 - len(raw) % 4) % 4)
        decoded = base64.b64decode(padded).decode("utf-8", errors="ignore")
        if "://" in decoded:
            raw = decoded
    except Exception:
        pass
    return [line.strip() for line in raw.splitlines() if "://" in line]

def parse_uri_to_outbound(uri, tag):
    if uri.startswith("vless://"):
        u = urllib.parse.urlparse(uri)
        q = urllib.parse.parse_qs(u.query)
        out = {
            "type": "vless",
            "tag": tag,
            "server": u.hostname,
            "server_port": u.port or 443,
            "uuid": u.username,
        }
        flow = q.get("flow", [""])[0]
        if flow:
            out["flow"] = flow
        sec = q.get("security", ["none"])[0]
        if sec in ("tls", "reality"):
            tls_obj = {
                "enabled": True,
                "server_name": q.get("sni", [u.hostname])[0],
                "utls": {"enabled": True, "fingerprint": q.get("fp", ["chrome"])[0]},
            }
            if sec == "reality":
                tls_obj["reality"] = {
                    "enabled": True,
                    "public_key": q.get("pbk", [""])[0],
                    "short_id": q.get("sid", [""])[0],
                }
            out["tls"] = tls_obj
        net = q.get("type", ["tcp"])[0]
        if net == "ws":
            out["transport"] = {
                "type": "ws",
                "path": q.get("path", ["/"])[0],
                "headers": {"Host": q.get("host", [u.hostname])[0]},
            }
        elif net == "grpc":
            out["transport"] = {
                "type": "grpc",
                "service_name": q.get("serviceName", [""])[0],
            }
        return out

    elif uri.startswith("vmess://"):
        b64 = uri[8:].strip()
        padded = b64 + "=" * ((4 - len(b64) % 4) % 4)
        v = json.loads(base64.b64decode(padded).decode("utf-8"))
        out = {
            "type": "vmess",
            "tag": tag,
            "server": v.get("add"),
            "server_port": int(v.get("port", 443)),
            "uuid": v.get("id"),
            "alter_id": int(v.get("aid", 0)),
            "security": v.get("scy", "auto"),
        }
        if v.get("tls") == "tls":
            out["tls"] = {
                "enabled": True,
                "server_name": v.get("sni") or v.get("host") or v.get("add"),
                "utls": {"enabled": True, "fingerprint": "chrome"},
            }
        if v.get("net") == "ws":
            out["transport"] = {
                "type": "ws",
                "path": v.get("path", "/"),
                "headers": {"Host": v.get("host") or v.get("add")},
            }
        return out

    elif uri.startswith("trojan://"):
        u = urllib.parse.urlparse(uri)
        q = urllib.parse.parse_qs(u.query)
        out = {
            "type": "trojan",
            "tag": tag,
            "server": u.hostname,
            "server_port": u.port or 443,
            "password": urllib.parse.unquote(u.username or ""),
            "tls": {
                "enabled": True,
                "server_name": q.get("sni", [u.hostname])[0],
                "utls": {"enabled": True, "fingerprint": q.get("fp", ["chrome"])[0]},
            },
        }
        if q.get("type", ["tcp"])[0] == "ws":
            out["transport"] = {
                "type": "ws",
                "path": q.get("path", ["/"])[0],
                "headers": {"Host": q.get("host", [u.hostname])[0]},
            }
        return out

    elif uri.startswith(("hysteria2://", "hy2://")):
        u = urllib.parse.urlparse(uri)
        q = urllib.parse.parse_qs(u.query)
        out = {
            "type": "hysteria2",
            "tag": tag,
            "server": u.hostname,
            "server_port": u.port or 443,
            "password": urllib.parse.unquote(u.username or ""),
            "tls": {
                "enabled": True,
                "server_name": q.get("sni", [u.hostname])[0],
                "insecure": q.get("insecure", ["0"])[0] == "1",
            },
        }
        if q.get("obfs", [""])[0] == "salamander":
            out["obfs"] = {
                "type": "salamander",
                "password": q.get("obfs-password", [""])[0],
            }
        return out

    return None

def build_and_reload():
    global last_hash
    links = fetch_sub_links(SUB_URL)
    if not links:
        print("[Sub] No valid links found in subscription.", flush=True)
        return

    inbounds = []
    outbounds = [{"type": "direct", "tag": "direct"}]
    rules = []
    clash_users = []

    for nid, sub_idx in NODE_MAP.items():
        if sub_idx >= len(links):
            print(f"[Node {nid}] Index {sub_idx} out of range (sub has {len(links)} links).", flush=True)
            continue

        srv_data = fetch_json(f"{PANEL_HOST}/api/v2/query/server/{nid}?key={API_KEY}").get("server", {})
        usr_data = fetch_json(f"{PANEL_HOST}/api/v2/query/users/{nid}?key={API_KEY}").get("users", [])

        in_tag = f"in-{nid}"
        out_tag = f"out-{nid}"
        out_obj = parse_uri_to_outbound(links[sub_idx], out_tag)
        if not out_obj:
            print(f"[Node {nid}] Unsupported URI protocol: {links[sub_idx][:25]}", flush=True)
            continue

        listen_port = int(srv_data.get("listeningport") or 30000 + nid)
        net_type = (srv_data.get("network") or "vless").lower()
        sec_type = (srv_data.get("security") or "reality").lower()
        sec_cfg = srv_data.get("securitySettings") or {}

        users_list = []
        for u in usr_data:
            tag_u = f"u_{nid}_{u['id']}"
            clash_users.append(tag_u)
            if net_type == "hysteria2":
                users_list.append({"name": tag_u, "password": u["uuid"]})
            else:
                entry = {"name": tag_u, "uuid": u["uuid"]}
                if (srv_data.get("networkSettings") or {}).get("flow"):
                        entry["flow"] = srv_data["networkSettings"]["flow"]
                users_list.append(entry)

        if net_type == "hysteria2":
            inb = {
                "type": "hysteria2",
                "tag": in_tag,
                "listen": "::",
                "listen_port": listen_port,
                "users": users_list,
                "tls": {
                    "enabled": True,
                    "certificate_path": "/etc/xmplus-sub-bridge/server.crt",
                    "key_path": "/etc/xmplus-sub-bridge/server.key",
                },
            }
        else:
            inb = {
                "type": "vless",
                "tag": in_tag,
                "listen": "::",
                "listen_port": listen_port,
                "users": users_list,
            }
            if sec_type == "reality":
                snames = sec_cfg.get("serverNames") or ["www.google.com"]
                inb["tls"] = {
                    "enabled": True,
                    "server_name": snames[0],
                    "reality": {
                        "enabled": True,
                        "handshake": {"server": snames[0], "server_port": 443},
                        "private_key": (sec_cfg.get("privatekey") or sec_cfg.get("privateKey") or ""),
                        "short_id": (sec_cfg.get("shortids") or sec_cfg.get("shortIds") or [""]),
                    },
                }

        inbounds.append(inb)
        outbounds.append(out_obj)
        rules.append({"inbound": [in_tag], "outbound": out_tag})

    full_cfg = {
        "log": {"level": "info"},
        "inbounds": inbounds,
        "outbounds": outbounds,
        "route": {"rules": rules, "final": "direct"},
        "experimental": {
            "clash_api": {
                "external_controller": "127.0.0.1:9090"
            }
        },
    }

    cfg_str = json.dumps(full_cfg, indent=2, sort_keys=True)
    if cfg_str != last_hash:
        with open(CONFIG_PATH, "w") as f:
            f.write(cfg_str)
        subprocess.run(["systemctl", "restart", "sing-box-bridge"], check=False)
        last_hash = cfg_str
        print(f"[Bridge] Config updated & sing-box reloaded ({len(inbounds)} nodes active).", flush=True)


# ================= TRAFFIC STATS (LOG + CLASH API -> XMPLUS) =================
_conn_cache = {}
_pending_traffic = {}
_online_ips = {}
_src_to_user = {}
_cid_to_src = {}
_traffic_lock = threading.Lock()

def watch_singbox_logs():
    re_from = re.compile(r"\[(\d+)\s+[^\]]+\]\s+inbound/\w+\[in-\d+\]:\s+inbound connection from\s+([^\s]+)")
    re_user = re.compile(r"\[(\d+)\s+[^\]]+\]\s+inbound/\w+\[in-\d+\]:\s+\[(u_\d+_\d+)\]")
    while True:
        try:
            proc = subprocess.Popen(
                ["journalctl", "-u", "sing-box-bridge", "-f", "-n", "0", "--no-pager"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
            )
            for line in proc.stdout:
                m1 = re_from.search(line)
                if m1:
                    with _traffic_lock:
                        _cid_to_src[m1.group(1)] = m1.group(2)
                        if len(_cid_to_src) > 5000:
                            _cid_to_src.clear()
                    continue
                m2 = re_user.search(line)
                if m2:
                    cid, uname = m2.group(1), m2.group(2)
                    with _traffic_lock:
                        src = _cid_to_src.pop(cid, None)
                        if src:
                            _src_to_user[src] = uname
                            if len(_src_to_user) > 5000:
                                _src_to_user.clear()
        except Exception:
            time.sleep(3)

def poll_clash_connections():
    while True:
        try:
            data = fetch_json("http://127.0.0.1:9090/connections")
            conns = data.get("connections") or []
            active_ids = set()
            current_online = {}
            with _traffic_lock:
                for c in conns:
                    cid = c.get("id")
                    if not cid:
                        continue
                    active_ids.add(cid)
                    u = int(c.get("upload", 0))
                    d = int(c.get("download", 0))
                    prev_u, prev_d = _conn_cache.get(cid, (0, 0))
                    du, dd = max(0, u - prev_u), max(0, d - prev_d)
                    _conn_cache[cid] = (u, d)

                    meta = c.get("metadata") or {}
                    sip = meta.get("sourceIP", "")
                    sport = meta.get("sourcePort", "")
                    src_key = f"[{sip}]:{sport}" if ":" in sip else f"{sip}:{sport}"
                    uname = _src_to_user.get(src_key, "")
                    if uname.startswith("u_") and sip:
                        parts = uname.split("_")
                        if len(parts) == 3 and parts[1].isdigit() and parts[2].isdigit():
                            current_online.setdefault((int(parts[1]), int(parts[2])), set()).add(sip)
                    if du == 0 and dd == 0:
                        continue
                    meta = c.get("metadata") or {}
                    sip = meta.get("sourceIP", "")
                    sport = meta.get("sourcePort", "")
                    src_key = f"[{sip}]:{sport}" if ":" in sip else f"{sip}:{sport}"
                    uname = _src_to_user.get(src_key, "")
                    if uname.startswith("u_"):
                        parts = uname.split("_")
                        if len(parts) == 3 and parts[1].isdigit() and parts[2].isdigit():
                            nid, uid = int(parts[1]), int(parts[2])
                            cur_u, cur_d = _pending_traffic.get((nid, uid), (0, 0))
                            _pending_traffic[(nid, uid)] = (cur_u + du, cur_d + dd)
                            pass

                _online_ips.clear()
                _online_ips.update(current_online)
                for old_cid in list(_conn_cache.keys()):
                    if old_cid not in active_ids:
                        del _conn_cache[old_cid]
        except Exception:
            pass
        time.sleep(1)

def flush_traffic_to_xmplus():
    with _traffic_lock:
        snapshot = dict(_pending_traffic)
        _pending_traffic.clear()
        online_snap = {k: list(v) for k, v in _online_ips.items()}
        _online_ips.clear()

    online_by_node = {}
    for (nid, uid), ips in online_snap.items():
        for ip in ips:
            online_by_node.setdefault(nid, []).append({"userid": uid, "ip": ip})
    for nid, opayload in online_by_node.items():
        try:
            fetch_json(f"{PANEL_HOST}/api/v2/query/users/online/{nid}?key={API_KEY}", data={"data": opayload})
            print(f"[Node {nid}] Online IPs reported ({len(opayload)}).", flush=True)
        except Exception as e:
            print(f"[Node {nid} Online Error] {e}", flush=True)

    if not snapshot:
        return

    by_node = {}
    for (nid, uid), (u, d) in snapshot.items():
        if u > 0 or d > 0:
            by_node.setdefault(nid, []).append({"userid": uid, "u": u, "d": d})

    for nid, payload in by_node.items():
        try:
            fetch_json(f"{PANEL_HOST}/api/v2/query/users/traffic/{nid}?key={API_KEY}", data={"data": payload})
            print(f"[Node {nid}] Traffic reported for {len(payload)} users.", flush=True)
        except Exception as e:
            print(f"[Node {nid} Traffic Error] {e}", flush=True)

if __name__ == "__main__":
    threading.Thread(target=watch_singbox_logs, daemon=True).start()
    threading.Thread(target=poll_clash_connections, daemon=True).start()
    while True:
        try:
            build_and_reload()
            flush_traffic_to_xmplus()
        except Exception as e:
            print(f"[Error] {e}", flush=True)
        time.sleep(SYNC_INTERVAL)
PYEOF

python3 - "$PANEL_HOST" "$API_KEY" "$SUB_URL" << 'PATCH'
import sys
p = "/etc/xmplus-sub-bridge/bridge.py"
s = open(p).read()
s = s.replace("__PANEL_HOST__", sys.argv[1].strip())
s = s.replace("__API_KEY__", sys.argv[2].strip())
s = s.replace("__SUB_URL__", sys.argv[3].strip())
open(p, "w").write(s)
PATCH

echo "[3/5] Creating systemd services..."
cat << 'SVCEOF' > /etc/systemd/system/sing-box-bridge.service
[Unit]
Description=Sing-Box Sub Bridge Core
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/sing-box run -c /etc/xmplus-sub-bridge/config.json
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVCEOF

cat << 'SVCEOF' > /etc/systemd/system/xmplus-sub-bridge.service
[Unit]
Description=XMPlus Sub Sync Manager
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 /etc/xmplus-sub-bridge/bridge.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVCEOF

echo "[4/5] Installing 'bridge' management menu..."
cat << 'MENUEOF' > /usr/local/bin/bridge
#!/bin/bash

BRIDGE_FILE="/etc/xmplus-sub-bridge/bridge.py"
CONFIG_FILE="/etc/xmplus-sub-bridge/config.json"

# Colors & Styles
BOLD='\033[1m'
DIM='\033[2m'
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
NC='\033[0m'

pause() {
    echo ""
    read -p "Press [Enter] to return to menu..."
}

draw_header() {
    clear
    local sync_stat=$(systemctl is-active xmplus-sub-bridge 2>/dev/null)
    local core_stat=$(systemctl is-active sing-box-bridge 2>/dev/null)
    local active_nodes=$(python3 -c "import json; cfg=json.load(open('$CONFIG_FILE')); print(len(cfg.get('inbounds',[])))" 2>/dev/null || echo "0")

    if [[ "$sync_stat" == "active" ]]; then sync_badge="${GREEN}● ACTIVE${NC}"; else sync_badge="${RED}● DOWN${NC}"; fi
    if [[ "$core_stat" == "active" ]]; then core_badge="${GREEN}● ACTIVE${NC}"; else core_badge="${RED}● DOWN${NC}"; fi

    echo -e "${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║${WHITE}${BOLD}               XMPLUS SUB-BRIDGE CONTROL PANEL                ${NC}${CYAN}║${NC}"
    echo -e "${CYAN}╠══════════════════════════════════════════════════════════════╣${NC}"
    echo -e "${CYAN}║${NC}  Sync Manager : $sync_badge    │  Sing-Box Core : $core_badge   ${CYAN}║${NC}"
    echo -e "${CYAN}║${NC}  Active Nodes : ${YELLOW}${BOLD}$active_nodes${NC}           │  Clash API      : ${GREEN}127.0.0.1:9090${NC}   ${CYAN}║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"
}

show_status() {
    echo -e "\n${CYAN}┌─[ Service & Port Status ]────────────────────────────────────┐${NC}"
    systemctl status xmplus-sub-bridge --no-pager | head -n 5
    echo ""
    systemctl status sing-box-bridge --no-pager | head -n 5
    echo -e "\n${CYAN}┌─[ Listening Ports ]──────────────────────────────────────────┐${NC}"
    ss -tulpn | grep sing-box | awk '{print "  " $1 "  ->  " $5}' || echo "  No active ports found!"
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
}

show_mapping() {
    echo -e "\n${CYAN}┌─[ Active Node Mapping (XMPlus <-> Purchased Sub) ]───────────┐${NC}"
    python3 - << 'PY'
import json, re

s = open("/etc/xmplus-sub-bridge/bridge.py").read()
m = re.search(r"NODE_MAP\s*=\s*\{([^}]*)\}", s, re.S)
nmap = {}
if m:
    for line in m.group(1).splitlines():
        line = line.split("#")[0].strip().rstrip(",")
        if ":" in line:
            k, v = line.split(":", 1)
            nmap[int(k.strip())] = int(v.strip())

try:
    cfg = json.load(open("/etc/xmplus-sub-bridge/config.json"))
    outs = {o["tag"]: o for o in cfg.get("outbounds", [])}
    ins = {i["tag"]: i for i in cfg.get("inbounds", [])}
    rules = cfg.get("route", {}).get("rules", [])
    if not rules:
        print("  No active rules in config.json")
    else:
        print(f"  {'XMPlus ID':<10} │ {'Port':<7} │ {'Sub Idx':<8} │ {'Protocol':<10} │ {'Target Server'}")
        print("  " + "─"*68)
        for r in rules:
            in_tag = r["inbound"][0]
            out_tag = r["outbound"]
            nid = int(in_tag.replace("in-", ""))
            idx = str(nmap.get(nid, "?"))
            port = str(ins.get(in_tag, {}).get("listen_port", "?"))
            o = outs.get(out_tag, {})
            proto = o.get('type', '?')
            target = f"{o.get('server', '?')}:{o.get('server_port', '?')}"
            print(f"  {nid:<10} │ {port:<7} │ [{idx:<5}] │ {proto:<10} │ {target}")
except Exception as e:
    print("  Error reading config.json:", e)
PY
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
}

list_sub_configs() {
    echo -e "\n${CYAN}┌─[ Purchased Subscription Configs ]───────────────────────────┐${NC}"
    python3 - << 'PY'
import urllib.request, base64, urllib.parse

s = open("/etc/xmplus-sub-bridge/bridge.py").read()
sub_lines = [line.split("=", 1)[1].strip().strip('"\'') for line in s.splitlines() if line.strip().startswith("SUB_URL")]
if not sub_lines:
    print("  SUB_URL not found in bridge.py!")
    exit()

sub_url = sub_lines[0]
try:
    req = urllib.request.Request(sub_url, headers={"User-Agent": "v2rayNG/1.8.5"})
    raw = urllib.request.urlopen(req, timeout=15).read().decode("utf-8", errors="ignore").strip()
    try:
        decoded = base64.b64decode(raw + "===").decode("utf-8", errors="ignore")
        if "://" in decoded:
            raw = decoded
    except Exception:
        pass
    links = [l.strip() for l in raw.splitlines() if "://" in l]
    print(f"  {'Idx':<6} │ {'Protocol':<9} │ {'Remark / Name':<25} │ {'Host:Port'}")
    print("  " + "─"*72)
    for idx, link in enumerate(links):
        name = urllib.parse.unquote(link.split("#", 1)[1]) if "#" in link else "Unnamed"
        name = (name[:22] + "..") if len(name) > 24 else name
        host = link.split("@", 1)[1].split("?")[0].split("#")[0] if "@" in link else ""
        proto = link.split("://")[0]
        print(f"  [{idx:<3}] │ {proto:<9} │ {name:<25} │ {host}")
except Exception as e:
    print("  Failed to fetch subscription:", e)
PY
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
}

add_node() {
    list_sub_configs
    echo ""
    read -p "  Enter XMPlus Node ID (e.g. 80): " NID
    read -p "  Enter Sub Config Index (e.g. 1): " IDX

    if [[ -z "$NID" || -z "$IDX" ]]; then
        echo -e "  ${RED}Error: Inputs cannot be empty!${NC}"
        return
    fi

    python3 - "$NID" "$IDX" << 'PY'
import sys, re

nid = int(sys.argv[1])
idx = int(sys.argv[2])
p = "/etc/xmplus-sub-bridge/bridge.py"
s = open(p).read()

m = re.search(r"(NODE_MAP\s*=\s*\{)(.*?)(\})", s, re.S)
if not m:
    print("  NODE_MAP not found!")
    sys.exit(1)

entries = {}
for line in m.group(2).splitlines():
    clean = line.split("#")[0].strip().rstrip(",")
    if ":" in clean:
        k, v = clean.split(":", 1)
        entries[int(k.strip())] = int(v.strip())

entries[nid] = idx
new_body = "\n" + "\n".join(f"    {k}: {v}," for k, v in sorted(entries.items())) + "\n"
s = s[:m.start(2)] + new_body + s[m.end(2):]
open(p, "w").write(s)
print(f"  [+] Added mapping: Node {nid} -> Sub Index {idx}")
PY

    echo -e "  ${YELLOW}Reloading services...${NC}"
    systemctl restart xmplus-sub-bridge
    sleep 3

    NEW_PORT=$(python3 -c "import json; cfg=json.load(open('$CONFIG_FILE')); print(next((i['listen_port'] for i in cfg.get('inbounds',[]) if i['tag']=='in-$NID'), ''))" 2>/dev/null)
    if [[ -n "$NEW_PORT" ]]; then
        ufw allow "$NEW_PORT"/tcp >/dev/null 2>&1
        echo -e "  ${GREEN}[✓] Port $NEW_PORT allowed in UFW and Node $NID is LIVE!${NC}"
    else
        echo -e "  ${RED}[!] Warning: Node $NID not generated in config.json. Check if Node ID exists in XMPlus.${NC}"
    fi
}

remove_node() {
    show_mapping
    echo ""
    read -p "  Enter XMPlus Node ID to remove: " NID
    if [[ -z "$NID" ]]; then return; fi

    python3 - "$NID" << 'PY'
import sys, re

nid = int(sys.argv[1])
p = "/etc/xmplus-sub-bridge/bridge.py"
s = open(p).read()
m = re.search(r"(NODE_MAP\s*=\s*\{)(.*?)(\})", s, re.S)
entries = {}
for line in m.group(2).splitlines():
    clean = line.split("#")[0].strip().rstrip(",")
    if ":" in clean:
        k, v = clean.split(":", 1)
        if int(k.strip()) != nid:
            entries[int(k.strip())] = int(v.strip())

new_body = "\n" + "\n".join(f"    {k}: {v}," for k, v in sorted(entries.items())) + "\n"
s = s[:m.start(2)] + new_body + s[m.end(2):]
open(p, "w").write(s)
print(f"  [-] Removed Node {nid} from NODE_MAP.")
PY

    systemctl restart xmplus-sub-bridge
    sleep 2
    echo -e "  ${GREEN}[✓] Configuration updated.${NC}"
}

change_sub_url() {
    CURRENT_SUB=$(grep -E "^\s*SUB_URL\s*=" "$BRIDGE_FILE" | head -n 1)
    echo -e "\n  ${CYAN}Current:${NC} $CURRENT_SUB"
    read -p "  Enter New Subscription URL: " NEW_SUB
    if [[ -z "$NEW_SUB" ]]; then return; fi

    python3 - "$NEW_SUB" << 'PY'
import sys, re
new_sub = sys.argv[1].strip()
p = "/etc/xmplus-sub-bridge/bridge.py"
s = open(p).read()
s = re.sub(r'^(\s*SUB_URL\s*=\s*).*$', f'\\1"{new_sub}"', s, flags=re.M)
open(p, "w").write(s)
print("  [+] SUB_URL updated successfully.")
PY

    systemctl restart xmplus-sub-bridge
    sleep 2
    echo -e "  ${GREEN}[✓] Services reloaded with new subscription.${NC}"
}

gen_reality_keys() {
    echo -e "\n${CYAN}┌─[ Reality X25519 Keypair Generator ]─────────────────────────┐${NC}"
    sing-box generate reality-keypair | sed 's/^/  /'
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
    echo -e "  ${DIM}Copy these keys into XMPlus -> Node -> Security Settings.${NC}"
}

live_connections() {
    echo -e "\n${CYAN}┌─[ Live Active Connections (Clash API) ]──────────────────────┐${NC}"
    curl -s http://127.0.0.1:9090/connections | python3 - << 'PY'
import sys, json
try:
    d = json.load(sys.stdin)
    conns = d.get("connections") or []
    up_mb = d.get("uploadTotal", 0) / (1024*1024)
    dl_mb = d.get("downloadTotal", 0) / (1024*1024)
    print(f"  Total Streams: {len(conns)}  │  Session Upload: {up_mb:.2f} MB  │  Session Download: {dl_mb:.2f} MB")
    print("  " + "─"*70)
    ips = {}
    for c in conns:
        m = c.get("metadata") or {}
        sip = m.get("sourceIP", "?")
        ntype = m.get("type", "?")
        ips[(sip, ntype)] = ips.get((sip, ntype), 0) + 1
    if not ips:
        print("  No active client connections right now.")
    else:
        print(f"  {'Client IP':<20} │ {'Inbound Tag':<16} │ {'Active Streams'}")
        print("  " + "─"*70)
        for (sip, ntype), cnt in ips.items():
            print(f"  {sip:<20} │ {ntype:<16} │ {cnt}")
except Exception as e:
    print("  Error querying Clash API:", e)
PY
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
}

test_outbounds() {
    echo -e "\n${CYAN}┌─[ Outbound Targets Connectivity Test ]───────────────────────┐${NC}"
    python3 - << 'PY'
import json, socket, time
cfg = json.load(open("/etc/xmplus-sub-bridge/config.json"))
for o in cfg.get("outbounds", []):
    if o.get("type") == "direct":
        continue
    srv = o.get("server")
    port = o.get("server_port")
    tag = o.get("tag")
    t0 = time.time()
    try:
        s = socket.create_connection((srv, port), timeout=3)
        s.close()
        ms = (time.time() - t0) * 1000
        print(f"  [✓] {tag:<10} -> {srv}:{port:<6} | ONLINE ({ms:.1f} ms)")
    except Exception as e:
        print(f"  [✗] {tag:<10} -> {srv}:{port:<6} | FAILED ({e})")
PY
    echo -e "${CYAN}└──────────────────────────────────────────────────────────────┘${NC}"
}

while true; do
    draw_header
    echo -e "  ${WHITE}${BOLD}NODE & SUBSCRIPTION MANAGEMENT${NC}"
    echo -e "   ${YELLOW}[1]${NC} View Active Node Mapping (XMPlus <-> Sub)"
    echo -e "   ${YELLOW}[2]${NC} List Purchased Subscription Configs"
    echo -e "   ${YELLOW}[3]${NC} Add New Node Mapping"
    echo -e "   ${YELLOW}[4]${NC} Remove Node Mapping"
    echo -e "   ${YELLOW}[5]${NC} Update Subscription URL"
    echo ""
    echo -e "  ${WHITE}${BOLD}DIAGNOSTICS & TOOLS${NC}"
    echo -e "   ${YELLOW}[6]${NC} Live Client Connections & Session Traffic"
    echo -e "   ${YELLOW}[7]${NC} Test Ping/TCP to Outbound Target Servers"
    echo -e "   ${YELLOW}[8]${NC} Generate New Reality Keypair"
    echo -e "   ${YELLOW}[9]${NC} View Live Sync & Traffic Logs"
    echo ""
    echo -e "  ${WHITE}${BOLD}SYSTEM${NC}"
    echo -e "   ${YELLOW}[10]${NC} Detailed Service & Port Status"
    echo -e "   ${YELLOW}[11]${NC} Restart Bridge Services"
    echo -e "   ${RED}[0]${NC}  Exit"
    echo -e "${CYAN}────────────────────────────────────────────────────────────────${NC}"
    read -p "  Select an option [0-11]: " CHOICE

    case $CHOICE in
        1) show_mapping; pause ;;
        2) list_sub_configs; pause ;;
        3) add_node; pause ;;
        4) remove_node; pause ;;
        5) change_sub_url; pause ;;
        6) live_connections; pause ;;
        7) test_outbounds; pause ;;
        8) gen_reality_keys; pause ;;
        9) echo -e "\n  ${YELLOW}Press Ctrl+C to exit live logs...${NC}\n"; sleep 1; journalctl -u xmplus-sub-bridge -f -n 30 ;;
        10) show_status; pause ;;
        11) systemctl restart xmplus-sub-bridge sing-box-bridge; echo -e "\n  ${GREEN}[✓] All bridge services restarted.${NC}"; pause ;;
        0) clear; exit 0 ;;
        *) echo -e "\n  ${RED}Invalid option!${NC}"; sleep 1 ;;
    esac
done

MENUEOF
chmod +x /usr/local/bin/bridge

echo "[5/5] Enabling services..."
systemctl daemon-reload
systemctl enable xmplus-sub-bridge sing-box-bridge >/dev/null 2>&1
systemctl restart xmplus-sub-bridge

echo ""
echo "=================================================="
echo " Installation Complete!"
echo " Type 'bridge' to open the control panel."
echo "=================================================="
