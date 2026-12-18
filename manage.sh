#!/usr/bin/env bash
set -e

CONF="/etc/hysteria/98.yaml"
SERVICE="hysteria-server@98"
LOG_FILE="/var/log/hysteria-users.log"
HY_PORT="8005"
IPSET_NAME="iran_ips"
IPVERSE_URL="https://raw.githubusercontent.com/ipverse/rir-ip/master/country/ir/ipv4-aggregated.txt"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

check_root() {
  if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}لطفاً با دسترسی root اجرا کنید.${NC}"
    exit 1
  fi
}

backup_conf() {
  if [[ -f "$CONF" ]]; then
    cp "$CONF" "${CONF}.bak.$(date +%F-%H%M)"
    echo -e "${GREEN}بکاپ گرفته شد: ${CONF}.bak.*${NC}"
  fi
}

update_hysteria() {
  echo -e "${YELLOW}در حال آپدیت هسته Hysteria 2...${NC}"
  bash <(curl -fsSL https://get.hy2.sh/)
  systemctl restart "$SERVICE" || true
  echo -e "${GREEN}وضعیت سرویس:${NC} $(systemctl is-active "$SERVICE")"
}

set_shecan_dns() {
  if [[ ! -f "$CONF" ]]; then
    echo -e "${RED}فایل $CONF پیدا نشد.${NC}"
    return
  fi
  backup_conf
  echo "1) Shecan (178.22.122.101:53)"
  echo "2) Shecan Secondary (185.51.200.2:53)"
  echo "3) Cloudflare (1.1.1.1:53)"
  read -rp "انتخاب DNS: " dns_choice
  case "$dns_choice" in
    1) DNS_ADDR="178.22.122.101:53" ;;
    2) DNS_ADDR="185.51.200.2:53" ;;
    3) DNS_ADDR="1.1.1.1:53" ;;
    *) echo "انتخاب نامعتبر"; return ;;
  esac

  if grep -q "resolver:" "$CONF"; then
    sed -i -E "s|addr:[[:space:]]*[0-9.]+:53|addr: ${DNS_ADDR}|g" "$CONF"
  else
    cat <<EOF >> "$CONF"

resolver:
  type: udp
  udp:
    addr: ${DNS_ADDR}
    timeout: 4s
EOF
  fi

  systemctl restart "$SERVICE"
  echo -e "${GREEN}DNS روی ${DNS_ADDR} ست شد. وضعیت:${NC} $(systemctl is-active "$SERVICE")"
}

apply_security_acl() {
  if [[ ! -f "$CONF" ]]; then
    echo -e "${RED}فایل $CONF پیدا نشد.${NC}"
    return
  fi
  backup_conf

  # حذف بخش قبلی acl در صورت وجود
  python3 - "$CONF" <<'PY'
import sys, re
path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as f:
    text = f.read()
text = re.sub(r'\nacl:\n(?:[ \t].*\n?)*', '\n', text)
with open(path, 'w', encoding='utf-8') as f:
    f.write(text.rstrip() + '\n')
PY

  cat <<'EOF' >> "$CONF"

acl:
  inline:
    # جلوگیری از نشت DoT و QUIC
    - reject(all, tcp/853)
    - reject(all, udp/853)
    - reject(all, udp/443)

    # بستن پورت‌های پرریسک خروجی
    - reject(all, tcp/22)
    - reject(all, tcp/23)
    - reject(all, tcp/135)
    - reject(all, tcp/139)
    - reject(all, tcp/445)
    - reject(all, tcp/1433)
    - reject(all, tcp/3306)
    - reject(all, tcp/3389)
    - reject(all, tcp/5432)
    - reject(all, tcp/6379)
    - reject(all, tcp/27017)

    # شاپرک، بانک مرکزی و پرداخت‌یارها
    - reject(suffix:shaparak.ir)
    - reject(suffix:cbi.ir)
    - reject(suffix:shaparak.com)
    - reject(suffix:pep.co.ir)
    - reject(suffix:behpardakht.com)
    - reject(suffix:asanpardakht.ir)
    - reject(suffix:sep.ir)
    - reject(suffix:zarinpal.com)
    - reject(suffix:zibal.ir)
    - reject(suffix:payping.ir)
    - reject(suffix:idpay.ir)
    - reject(suffix:sadadpsp.ir)

    # بانک‌های ایرانی و نئوبانک‌ها
    - reject(suffix:bsi.ir)
    - reject(suffix:ebanking.bsi.ir)
    - reject(suffix:my.bsi.ir)
    - reject(suffix:sepino.ir)
    - reject(suffix:sepinobank.ir)
    - reject(suffix:bmi.ir)
    - reject(suffix:sepahbank.ir)
    - reject(suffix:banksepah.ir)
    - reject(suffix:bankmellat.ir)
    - reject(suffix:mellatbank.ir)
    - reject(suffix:sb24.ir)
    - reject(suffix:sb24.com)
    - reject(suffix:tejaratbank.ir)
    - reject(suffix:refah-bank.ir)
    - reject(suffix:bank-maskan.ir)
    - reject(suffix:bki.ir)
    - reject(suffix:enbank.ir)
    - reject(suffix:sina24.ir)
    - reject(suffix:sinabank.ir)
    - reject(suffix:qmb.ir)
    - reject(suffix:bankghavamin.ir)
    - reject(suffix:izbank.ir)
    - reject(suffix:iran-zamin.com)
    - reject(suffix:day24.ir)
    - reject(suffix:bank-day.ir)
    - reject(suffix:karafarinbank.ir)
    - reject(suffix:postbank.ir)
    - reject(suffix:tosee-taavon.ir)
    - reject(suffix:hibank24.ir)
    - reject(suffix:gardeshgari-bank.ir)
    - reject(suffix:tourismbank.ir)
    - reject(suffix:bpi.ir)
    - reject(suffix:bankpasargad.com)
    - reject(suffix:parsian-bank.ir)
    - reject(suffix:blubank.com)
    - reject(suffix:blubank.ir)
    - reject(suffix:bankino.digital)
    - reject(suffix:wepod.ir)
    - reject(suffix:resalat.ir)
    - reject(suffix:rqbank.ir)
    - reject(suffix:bankshahr.ir)
    - reject(suffix:shahr-bank.ir)
    - reject(suffix:middleeastbank.ir)
    - reject(suffix:ttbank.ir)
    - reject(suffix:edbi.ir)

    # صرافی‌های ارز دیجیتال ایرانی
    - reject(suffix:nobitex.ir)
    - reject(suffix:wallex.ir)
    - reject(suffix:ramzinex.com)
    - reject(suffix:ramzinex.ir)
    - reject(suffix:bitpin.ir)
    - reject(suffix:tabdeal.org)
    - reject(suffix:tabdeal.ir)
    - reject(suffix:exir.io)
    - reject(suffix:bit24.cash)
    - reject(suffix:bit24.ir)
    - reject(suffix:ompinex.com)
    - reject(suffix:ompfinex.com)
    - reject(suffix:tetherland.com)
    - reject(suffix:tetherland.ir)
    - reject(suffix:abantether.com)
    - reject(suffix:exnovin.io)
    - reject(suffix:ok-ex.io)
    - reject(suffix:okex.ir)
    - reject(suffix:sarraf.app)
    - reject(suffix:pooleno.ir)
    - reject(suffix:sarmayex.com)
    - reject(suffix:banex.ir)
    - reject(suffix:coinkade.ir)
    - reject(suffix:arzinja.info)
EOF

  systemctl restart "$SERVICE"
  echo -e "${GREEN}محدودیت ضد هک و مسدودسازی بانک‌ها/صرافی‌ها اعمال شد. وضعیت:${NC} $(systemctl is-active "$SERVICE")"
}

setup_logging() {
  timedatectl set-timezone Asia/Tehran
  touch "$LOG_FILE"
  chown syslog:adm "$LOG_FILE" 2>/dev/null || chown root:adm "$LOG_FILE"
  chmod 640 "$LOG_FILE"

  cat <<'EOF' > /etc/rsyslog.d/30-hysteria-users.conf
if ($msg contains 'client connected' or $msg contains 'client disconnected' or ($msg contains 'reqAddr' and $msg contains 'rejected' and not ($msg contains '10.10.34.36'))) then /var/log/hysteria-users.log
& stop
EOF
  systemctl restart rsyslog

  cat <<'EOF' > /etc/logrotate.d/hysteria-users
/var/log/hysteria-users.log {
    su root syslog
    daily
    rotate 90
    compress
    missingok
    notifempty
    create 0640 syslog adm
}
EOF
  echo -e "${GREEN}ثبت لاگ ۹۰ روزه به وقت تهران فعال شد: $LOG_FILE${NC}"
}

view_logs() {
  if [[ ! -f "$LOG_FILE" ]]; then
    echo -e "${RED}فایل لاگ هنوز ساخته نشده. اول گزینه راه‌اندازی لاگ را بزن.${NC}"
    return
  fi
  echo "1) ۳۰ خط آخر (تمیز)"
  echo "2) رصد زنده (Live)"
  echo "3) فقط تلاش‌های مسدودشده (rejected)"
  echo "4) جستجو بر اساس IP یا ID"
  read -rp "انتخاب: " lchoice
  case "$lchoice" in
    1) sed -r 's/#011/ | /g; s/#033\[[0-9;]*m//g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \| //g' "$LOG_FILE" | tail -n 30 ;;
    2) tail -f "$LOG_FILE" | sed -r 's/#011/ | /g; s/#033\[[0-9;]*m//g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \| //g' ;;
    3) grep "rejected" "$LOG_FILE" | sed -r 's/#011/ | /g; s/#033\[[0-9;]*m//g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \| //g' | tail -n 50 ;;
    4) read -rp "IP یا ID را وارد کن: " q; grep "$q" "$LOG_FILE" | sed -r 's/#011/ | /g; s/#033\[[0-9;]*m//g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \| //g' | tail -n 50 ;;
  esac
}

manage_iran_firewall() {
  echo "1) فعال‌سازی محدودیت پورت ${HY_PORT} UDP فقط برای IP ایران (ipverse)"
  echo "2) غیرفعال‌سازی محدودیت و باز کردن پورت ${HY_PORT} برای همه"
  echo "3) نمایش وضعیت فعلی فایروال و لیست IP ایران"
  read -rp "انتخاب: " fw_choice
  case "$fw_choice" in
    1)
      echo -e "${YELLOW}در حال نصب پیش‌نیازها و دانلود لیست IP ایران...${NC}"
      apt update -qq && apt install -y ipset curl iptables-persistent >/dev/null
      ipset create "$IPSET_NAME" hash:net -exist
      ipset flush "$IPSET_NAME"
      curl -fSL "$IPVERSE_URL" -o /tmp/ir.zone
      grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' /tmp/ir.zone | awk -v set="$IPSET_NAME" '{print "add " set " " $1 " -exist"}' | ipset restore
      COUNT=$(ipset list "$IPSET_NAME" | awk -F': ' '/Number of entries/{print $2}')
      if [[ -z "$COUNT" || "$COUNT" -lt 100 ]]; then
        echo -e "${RED}خطا: لیست IP ایران خالی یا ناقص است (تعداد: ${COUNT:-0}). قانون اعمال نشد.${NC}"
        return
      fi

      # حذف قوانین تکراری قبلی و اعمال به ترتیب درست
      while iptables -D INPUT -p udp --dport "$HY_PORT" -m set --match-set "$IPSET_NAME" src -j ACCEPT 2>/dev/null; do :; done
      while iptables -D INPUT -p udp --dport "$HY_PORT" -j DROP 2>/dev/null; do :; done
      iptables -I INPUT -p udp --dport "$HY_PORT" -j DROP
      iptables -I INPUT -p udp --dport "$HY_PORT" -m set --match-set "$IPSET_NAME" src -j ACCEPT

      ipset save > /etc/ipset.conf
      netfilter-persistent save >/dev/null

      # ثبت بدون تداخل آپدیت هفتگی و بازیابی بعد از ریبوت
      (crontab -l 2>/dev/null | grep -v "ipverse/rir-ip" | grep -v "@reboot ipset restore < /etc/ipset.conf"; \
       echo "0 4 * * 1 curl -fsSL $IPVERSE_URL | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$' | awk '{print \"add $IPSET_NAME \" \$1 \" -exist\"}' | ipset restore && ipset save > /etc/ipset.conf"; \
       echo "@reboot ipset restore < /etc/ipset.conf") | crontab -

      echo -e "${GREEN}فایروال فعال شد! تعداد رنج IP ایران: ${COUNT}${NC}"
      ;;
    2)
      while iptables -D INPUT -p udp --dport "$HY_PORT" -m set --match-set "$IPSET_NAME" src -j ACCEPT 2>/dev/null; do :; done
      while iptables -D INPUT -p udp --dport "$HY_PORT" -j DROP 2>/dev/null; do :; done
      netfilter-persistent save >/dev/null
      echo -e "${GREEN}محدودیت برداشته شد. پورت ${HY_PORT} UDP اکنون برای همه باز است.${NC}"
      ;;
    3)
      echo -e "${YELLOW}--- تعداد IP ایران در ipset ---${NC}"
      ipset list "$IPSET_NAME" 2>/dev/null | grep "Number of entries" || echo "لیست ساخته نشده"
      echo -e "${YELLOW}--- قوانین iptables پورت ${HY_PORT} ---${NC}"
      iptables -L INPUT -n -v --line-numbers | grep "$HY_PORT" || echo "قانونی فعال نیست"
      echo -e "${YELLOW}--- کرون‌جاب‌های مرتبط ---${NC}"
      crontab -l 2>/dev/null | grep -E "ipverse|ipset restore" || echo "کرون‌جابی ثبت نشده"
      ;;
    *) echo "انتخاب نامعتبر" ;;
  esac
}

check_root

# ساخت خودکار دستور کوتاه hm
if [[ ! -f /usr/local/bin/hm ]]; then
  cat <<'EOF' > /usr/local/bin/hm
#!/usr/bin/env bash
bash <(curl -Ls https://raw.githubusercontent.com/mohammadoaaakd/hy2-xmplus/main/manage.sh)
EOF
  chmod +x /usr/local/bin/hm
  echo -e "${GREEN}دستور کوتاه hm فعال شد! دفعات بعد فقط تایپ کن: hm${NC}"
fi

while true; do
  echo ""
  echo "========== Hysteria 2 Manager (hy2-xmplus) =========="
  echo "1) آپدیت هسته Hysteria 2"
  echo "2) ست کردن سریع DNS (شکن / کلودفلر)"
  echo "3) اعمال محدودیت ضد هک و مسدودسازی بانک‌ها/صرافی‌ها"
  echo "4) راه‌اندازی لاگ ۹۰ روزه کاربران (rsyslog + logrotate)"
  echo "5) مشاهده تمیز لاگ کاربران"
  echo "6) وضعیت سرویس و بکاپ سریع کانفیگ"
  echo "7) محدود کردن پورت ${HY_PORT} فقط به IP ایران (ipset)"
  echo "0) خروج"
  read -rp "انتخاب شما: " opt
  case "$opt" in
    1) update_hysteria ;;
    2) set_shecan_dns ;;
    3) apply_security_acl ;;
    4) setup_logging ;;
    5) view_logs ;;
    6) backup_conf; systemctl status "$SERVICE" --no-pager -l | head -n 15 ;;
    7) manage_iran_firewall ;;
    0) exit 0 ;;
    *) echo "گزینه نامعتبر" ;;
  esac
done
