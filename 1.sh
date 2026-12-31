#!/bin/bash
set -e

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Ошибка: запустите скрипт от root или через sudo${NC}"
    exit 1
fi

read -r -p "Домен форума [freeforum24.pp.ua]: " DOMAIN
DOMAIN=${DOMAIN:-freeforum24.pp.ua}
WEB_ROOT="/var/www/$DOMAIN/html"
PHP_VER="8.4"
PHP_SOCK="/run/php/php${PHP_VER}-fpm.sock"
FTP_USER="ftpuser"
MYSQL_DB="xenforo_db"
MYSQL_USER="xenforo_user"
PASV_MIN=40000
PASV_MAX=40100

echo -e "${YELLOW}Генерация случайных паролей (без спецсимволов)...${NC}"
MYSQL_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 20)
FTP_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)
XENFORO_ADMIN_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)
XENFORO_ADMIN_USER="admin"
XENFORO_ADMIN_EMAIL="notification@freeforum24.pp.ua"
MAILBOX_USER="notification"
MAILBOX_EMAIL="notification@freeforum24.pp.ua"
MAILBOX_PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24)
ROUNDCUBE_DES_KEY=$(tr -dc 'A-Fa-f0-9' </dev/urandom | head -c 24)
XENFORO_BOARD_TITLE="My XenForo Forum"

echo -e "${GREEN}Пароли сгенерированы.${NC}"
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN} Nginx + PHP ${PHP_VER} + Redis + MariaDB + phpMyAdmin + FTP + XenForo${NC}"
echo -e "${GREEN}============================================${NC}"

# ==========================================================
#  1. Исправление репозиториев
# ==========================================================
echo -e "\n${YELLOW}[1/13] Исправление репозиториев и очистка кэша...${NC}"
grep -rl "ua.archive.ubuntu.com" /etc/apt/ 2>/dev/null | xargs sed -i 's/ua\.archive\.ubuntu\.com/archive.ubuntu.com/g' 2>/dev/null || true
grep -rl "ua.ports.ubuntu.com" /etc/apt/ 2>/dev/null | xargs sed -i 's/ua\.ports\.ubuntu\.com/ports.ubuntu.com/g' 2>/dev/null || true
echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4
apt-get clean
rm -rf /var/lib/apt/lists/*
export DEBIAN_FRONTEND=noninteractive
apt-get update -y --fix-missing
apt-get --fix-broken install -y

# ==========================================================
#  2. Базовые пакеты
# ==========================================================
echo -e "\n${YELLOW}[2/13] Подготовка окружения...${NC}"
apt-get install -y software-properties-common curl gnupg2 ca-certificates lsb-release iptables iptables-persistent unzip wget git certbot python3-certbot-nginx python3-certbot-dns-cloudflare postfix opendkim opendkim-tools python3
add-apt-repository -y ppa:ondrej/php
apt-get update -y

# ==========================================================
#  3. Установка стека (Nginx, PHP, Redis, MariaDB)
# ==========================================================
echo -e "\n${YELLOW}[3/13] Установка Nginx, PHP ${PHP_VER}-FPM, Redis, MariaDB и почтовых служб...${NC}"
echo "roundcube-core roundcube/dbconfig-install boolean true" | debconf-set-selections
echo "roundcube-core roundcube/database-type select sqlite3" | debconf-set-selections
echo "roundcube-core roundcube/reconfigure-webserver multiselect none" | debconf-set-selections
apt-get install -y \
nginx \
redis-server \
php${PHP_VER}-fpm \
php${PHP_VER}-cli \
php${PHP_VER}-common \
php${PHP_VER}-mysql \
php${PHP_VER}-curl \
php${PHP_VER}-gd \
php${PHP_VER}-mbstring \
php${PHP_VER}-xml \
php${PHP_VER}-zip \
php${PHP_VER}-intl \
php${PHP_VER}-opcache \
php${PHP_VER}-readline \
php${PHP_VER}-soap \
php${PHP_VER}-bcmath \
php${PHP_VER}-redis \
php${PHP_VER}-imagick \
php${PHP_VER}-sqlite3 \
dovecot-imapd \
roundcube-core \
roundcube-sqlite3

echo -e "${GREEN}Стек успешно установлен.${NC}"
php${PHP_VER} -v | head -n 1

# ==========================================================
#  4. Подготовка директорий
# ==========================================================
echo -e "\n${YELLOW}[4/13] Подготовка директорий...${NC}"
mkdir -p "$WEB_ROOT"

# ==========================================================
#  5. Установка XenForo с GitHub
# ==========================================================
echo -e "\n${YELLOW}[5/13] Установка XenForo с GitHub...${NC}"
TEMP_DIR="/tmp/xenforo-install"
rm -rf "$TEMP_DIR"
mkdir -p "$TEMP_DIR"
cd "$TEMP_DIR"

echo -e "${YELLOW}Скачивание XenForo из репозитория RamzST-MC/Xenforo...${NC}"
if git clone https://github.com/RamzST-MC/Xenforo.git xenforo 2>/dev/null; then
    echo -e "${GREEN}XenForo успешно загружен.${NC}"
else
    echo -e "${YELLOW}Скачиваем как ZIP архив...${NC}"
    wget -q -O xenforo.zip https://github.com/RamzST-MC/Xenforo/archive/refs/heads/main.zip
    unzip -q xenforo.zip
    mv Xenforo-main xenforo
fi

echo -e "${YELLOW}Копирование файлов в ${WEB_ROOT}...${NC}"
if [ -d "xenforo/upload" ]; then
    cp -r xenforo/upload/* "$WEB_ROOT/"
else
    cp -r xenforo/* "$WEB_ROOT/"
fi

echo -e "${YELLOW}Настройка прав доступа...${NC}"
chown -R www-data:www-data "$WEB_ROOT"
chmod -R 755 "$WEB_ROOT"
chmod -R 777 "$WEB_ROOT/data" 2>/dev/null || true
chmod -R 777 "$WEB_ROOT/internal_data" 2>/dev/null || true

cd /
rm -rf "$TEMP_DIR"

# ==========================================================
#  6. Установка и настройка MariaDB
# ==========================================================
echo -e "\n${YELLOW}[6/13] Настройка MariaDB...${NC}"
apt-get install -y mariadb-server mariadb-client
systemctl start mariadb
systemctl enable mariadb

echo -e "${YELLOW}Создание базы данных для XenForo...${NC}"
mysql -u root <<EOF
DROP USER IF EXISTS '${MYSQL_USER}'@'localhost';
DROP USER IF EXISTS '${MYSQL_USER}'@'%';
DROP DATABASE IF EXISTS ${MYSQL_DB};
CREATE DATABASE ${MYSQL_DB} CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '${MYSQL_USER}'@'localhost' IDENTIFIED BY '${MYSQL_PASS}';
CREATE USER '${MYSQL_USER}'@'%' IDENTIFIED BY '${MYSQL_PASS}';
GRANT ALL PRIVILEGES ON ${MYSQL_DB}.* TO '${MYSQL_USER}'@'localhost';
GRANT ALL PRIVILEGES ON ${MYSQL_DB}.* TO '${MYSQL_USER}'@'%';
FLUSH PRIVILEGES;
EOF

echo -e "${GREEN}База данных ${MYSQL_DB} создана.${NC}"
echo -e "${YELLOW}Проверка подключения к MySQL...${NC}"
if mysql -u "${MYSQL_USER}" -p"${MYSQL_PASS}" -e "SELECT 1;" "${MYSQL_DB}" 2>/dev/null; then
    echo -e "${GREEN}✓ Подключение к MySQL успешно!${NC}"
else
    echo -e "${RED}✗ Ошибка подключения к MySQL!${NC}"
    exit 1
fi

# ==========================================================
#  7. Создание config.php (с подключенным Redis)
# ==========================================================
echo -e "\n${YELLOW}[7/13] Создание config.php (MySQL + Redis)...${NC}"
rm -f "$WEB_ROOT/src/config.php"
cat > "$WEB_ROOT/src/config.php" <<XENCONFIG
<?php
\$config['db']['host'] = 'localhost';
\$config['db']['port'] = 3306;
\$config['db']['username'] = '${MYSQL_USER}';
\$config['db']['password'] = '${MYSQL_PASS}';
\$config['db']['dbname'] = '${MYSQL_DB}';
\$config['db']['socket'] = null;
\$config['fullUnicode'] = true;

// Настройки Redis для кэширования
\$config['cache']['enabled'] = true;
\$config['cache']['provider'] = 'Redis';
\$config['cache']['config'] = [
    'host' => '127.0.0.1',
    'port' => 6379
];
XENCONFIG

chown www-data:www-data "$WEB_ROOT/src/config.php"
chmod 644 "$WEB_ROOT/src/config.php"

systemctl restart php${PHP_VER}-fpm

# ==========================================================
#  8. Настройка Nginx (Прямая работа с PHP-FPM, без Apache)
# ==========================================================
echo -e "\n${YELLOW}[8/13] Настройка Nginx для XenForo...${NC}"
cat <<NGINX_CONF > /etc/nginx/sites-available/${DOMAIN}
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN} www.${DOMAIN};
    
    root ${WEB_ROOT};
    index index.php;
    
    client_max_body_size 100M;
    
    fastcgi_buffer_size 128k;
    fastcgi_buffers 4 256k;
    fastcgi_busy_buffers_size 256k;
    
    access_log /var/log/nginx/${DOMAIN}-access.log;
    error_log /var/log/nginx/${DOMAIN}-error.log;

    # Защита системных папок XenForo
    location ~* ^/(internal_data|src|library)/ {
        deny all;
    }
    location ~* /(composer\.json|composer\.lock|phpunit\.xml|\.git) {
        deny all;
    }
    location ~ /\.(?!well-known/acme-challenge/) {
        deny all;
        access_log off;
        log_not_found off;
    }

    # Кэширование статики
    location ~* \.(jpg|jpeg|gif|png|css|js|ico|webp|tiff|ttf|svg|woff|woff2|eot|mp4|webm|ogg|mp3|wav|flac|pdf)\$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
        log_not_found off;
        access_log off;
    }

    # Маршрутизация XenForo
    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    # Обработка PHP
    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:${PHP_SOCK};
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param PHP_VALUE "upload_max_filesize=64M \n post_max_size=64M \n max_execution_time=300 \n max_input_time=300";
        include fastcgi_params;
        fastcgi_read_timeout 300;
    }
}
NGINX_CONF

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/${DOMAIN} /etc/nginx/sites-enabled/

# ==========================================================
#  9. vsftpd + пассивный режим
# ==========================================================
echo -e "\n${YELLOW}[9/13] Установка vsftpd с пассивным режимом...${NC}"
apt-get install -y vsftpd
mkdir -p /etc/vsftpd

if [ -f "/etc/vsftpd.conf" ]; then
    CONF_FILE="/etc/vsftpd.conf"
else
    CONF_FILE="/etc/vsftpd/vsftpd.conf"
fi

[ -f "$CONF_FILE" ] && cp "$CONF_FILE" "${CONF_FILE}.bak.$(date +%s)"

cat <<EOF > "$CONF_FILE"
listen=YES
listen_ipv6=NO
anonymous_enable=NO
local_enable=YES
write_enable=YES
local_umask=000
file_open_mode=0777
chroot_local_user=NO
allow_writeable_chroot=YES
dirmessage_enable=YES
use_localtime=YES
xferlog_enable=YES
connect_from_port_20=YES
pam_service_name=vsftpd
ssl_enable=NO
secure_chroot_dir=/var/run/vsftpd/empty
pasv_enable=YES
pasv_min_port=${PASV_MIN}
pasv_max_port=${PASV_MAX}
EOF

mkdir -p /var/run/vsftpd/empty
PAM_FILE="/etc/pam.d/vsftpd"
if [ -f "$PAM_FILE" ]; then
    sed -i 's/^auth[[:space:]]*required[[:space:]]*pam_shells\.so/#auth required pam_shells.so/' "$PAM_FILE"
fi

if ! grep -q "/usr/sbin/nologin" /etc/shells 2>/dev/null; then
    echo "/usr/sbin/nologin" >> /etc/shells
fi

if id "$FTP_USER" &>/dev/null; then
    usermod -u 0 -g root "$FTP_USER" 2>/dev/null || true
    usermod -aG root "$FTP_USER" 2>/dev/null || true
    usermod -s /usr/sbin/nologin "$FTP_USER"
    echo "$FTP_USER:$FTP_PASS" | chpasswd
else
    useradd -m -s /usr/sbin/nologin -u 0 -o -g root "$FTP_USER"
    echo "$FTP_USER:$FTP_PASS" | chpasswd
fi

# ==========================================================
#  10. phpMyAdmin + iptables NAT + Firewall
# ==========================================================
echo -e "\n${YELLOW}[10/13] Установка phpMyAdmin и настройка Firewall...${NC}"
debconf-set-selections <<< "phpmyadmin phpmyadmin/mysql/admin-pass password ${MYSQL_PASS}"
debconf-set-selections <<< "phpmyadmin phpmyadmin/mysql/app-pass password ${MYSQL_PASS}"
debconf-set-selections <<< "phpmyadmin phpmyadmin/dbconfig-install boolean true"
debconf-set-selections <<< "phpmyadmin phpmyadmin/reconfigure-webserver multiselect none"
apt-get install -y phpmyadmin

ln -sf /usr/share/phpmyadmin ${WEB_ROOT}/phpmyadmin

EXT_IF=$(ip route | grep default | awk '{print $5}' | head -1)
modprobe nf_conntrack_ftp
modprobe nf_nat_ftp 2>/dev/null || true
echo "nf_conntrack_ftp" > /etc/modules-load.d/ftp.conf
echo "nf_nat_ftp" >> /etc/modules-load.d/ftp.conf 2>/dev/null || true

PUBLIC_IP=$(curl -s https://api.ipify.org 2>/dev/null || echo "$DOMAIN")

iptables -t nat -A POSTROUTING -o $EXT_IF -p tcp --sport 20:21 -j SNAT --to-source $PUBLIC_IP 2>/dev/null || true
iptables -t nat -A POSTROUTING -o $EXT_IF -p tcp --dport ${PASV_MIN}:${PASV_MAX} -j SNAT --to-source $PUBLIC_IP 2>/dev/null || true

if command -v ufw &> /dev/null; then
    ufw allow 80/tcp
    ufw allow 443/tcp
    ufw allow 20/tcp
    ufw allow 21/tcp
    ufw allow 22/tcp
    ufw allow 25/tcp
    ufw allow 993/tcp
    ufw allow 3306/tcp
    ufw allow ${PASV_MIN}:${PASV_MAX}/tcp
    ufw --force enable 2>/dev/null || true
fi
netfilter-persistent save 2>/dev/null || true

# ==========================================================
#  11. TLS сертификат Let's Encrypt
# ==========================================================
echo -e "\n${YELLOW}[11/13] Выпуск TLS-сертификата для сайта...${NC}"
read -r -p "Email для уведомлений Let's Encrypt (например admin@${DOMAIN}): " CERTBOT_EMAIL
if [ -z "${CERTBOT_EMAIL}" ]; then
    echo -e "${RED}Нужен email для регистрации сертификата Let's Encrypt.${NC}"
    exit 1
fi

nginx -t
systemctl restart nginx

# DNS-зону регистрируют у DNS-провайдера домена; сервер проверяет A-запись до Certbot.
PUBLIC_IP=$(curl --fail -4fsS --max-time 10 https://api.ipify.org || true)
if [ -z "${PUBLIC_IP}" ]; then
    echo -e "${RED}Не удалось определить публичный IPv4 сервера.${NC}"
    exit 1
fi
DOMAIN_IPS=$(getent ahostsv4 "${DOMAIN}" | awk '{print $1}' | sort -u || true)
DNS_PROXY_CONFIRMED=0

confirm_proxy_origin() {
    echo -e "${YELLOW}Публичный DNS отвечает адресом прокси/CDN: ${DOMAIN_IPS:-${WWW_IPS:-не найден}}.${NC}"
    read -r -p "Включён Cloudflare/CDN и origin A-запись этого имени в панели указывает на ${PUBLIC_IP}? [y/N]: " PROXY_CONFIRM
    case "${PROXY_CONFIRM}" in
        y|Y|yes|YES)
            DNS_PROXY_CONFIRMED=1
            echo -e "${GREEN}Продолжаю через прокси. Certbot дополнительно проверит доступность сайта.${NC}"
            ;;
        *)
            echo -e "${RED}Проверьте origin A-записи @ и www: обе должны указывать на ${PUBLIC_IP}.${NC}"
            exit 1
            ;;
    esac
}

if ! printf '%s\n' "${DOMAIN_IPS}" | grep -Fxq "${PUBLIC_IP}"; then
    echo -e "${YELLOW}DNS домена не показывает IP origin напрямую: ${DOMAIN_IPS:-нет записей}.${NC}"
    confirm_proxy_origin
fi

if [ "${DNS_PROXY_CONFIRMED}" -eq 0 ]; then
    echo -e "${GREEN}DNS ${DOMAIN} → ${PUBLIC_IP} подтверждён напрямую.${NC}"
else
    echo -e "${GREEN}Прокси/CDN подтверждён; origin A-запись должна быть ${PUBLIC_IP}.${NC}"
fi
echo -e "${YELLOW}Почтовые MX, SPF и DKIM записи настройте у DNS-провайдера, используя значения SMTP/почтового сервиса. Не меняйте MX без инструкций провайдера.${NC}"

CERTBOT_DOMAINS=(-d "${DOMAIN}")
WWW_IPS=$(getent ahostsv4 "www.${DOMAIN}" | awk '{print $1}' | sort -u || true)
if [ -n "${WWW_IPS}" ]; then
    if ! printf '%s\n' "${WWW_IPS}" | grep -Fxq "${PUBLIC_IP}" && [ "${DNS_PROXY_CONFIRMED}" -eq 0 ]; then
        DOMAIN_IPS="${WWW_IPS}"
        echo -e "${YELLOW}DNS www.${DOMAIN} не показывает IP origin напрямую: ${WWW_IPS}.${NC}"
        confirm_proxy_origin
    fi
    CERTBOT_DOMAINS+=(-d "www.${DOMAIN}")
else
    echo -e "${YELLOW}Запись www.${DOMAIN} не найдена; сертификат будет только для ${DOMAIN}. Создайте A запись www → ${PUBLIC_IP}, чтобы включить www.${NC}"
fi
certbot --nginx --non-interactive --agree-tos --redirect \
    --email "${CERTBOT_EMAIL}" "${CERTBOT_DOMAINS[@]}"

# ==========================================================
#  12. Собственный исходящий SMTP + DKIM
# ==========================================================
echo -e "\n${YELLOW}[12/13] Настройка собственной отправки почты...${NC}"
MAIL_DOMAIN="freeforum24.pp.ua"
MAIL_HOSTNAME="mail.${MAIL_DOMAIN}"
DKIM_SELECTOR="mail"

if id "${MAILBOX_USER}" >/dev/null 2>&1; then
    echo "${MAILBOX_USER}:${MAILBOX_PASS}" | chpasswd
else
    useradd --create-home --shell /usr/sbin/nologin "${MAILBOX_USER}"
    echo "${MAILBOX_USER}:${MAILBOX_PASS}" | chpasswd
fi
install -d -o "${MAILBOX_USER}" -g "${MAILBOX_USER}" "/home/${MAILBOX_USER}/Maildir/cur" "/home/${MAILBOX_USER}/Maildir/new" "/home/${MAILBOX_USER}/Maildir/tmp"
DKIM_DIR="/etc/opendkim/keys/${MAIL_DOMAIN}"
mkdir -p "${DKIM_DIR}"
if [ ! -s "${DKIM_DIR}/${DKIM_SELECTOR}.private" ]; then
    opendkim-genkey -b 2048 -d "${MAIL_DOMAIN}" -s "${DKIM_SELECTOR}" -D "${DKIM_DIR}"
fi
chown -R opendkim:opendkim /etc/opendkim/keys
chmod 750 /etc/opendkim/keys "${DKIM_DIR}"
chmod 600 "${DKIM_DIR}/${DKIM_SELECTOR}.private"

cat > /etc/opendkim.conf <<EOF
Syslog yes
UMask 007
Mode sv
Canonicalization relaxed/simple
UserID opendkim:opendkim
PidFile /run/opendkim/opendkim.pid
Socket inet:8891@127.0.0.1
KeyTable file:/etc/opendkim/key.table
SigningTable refile:/etc/opendkim/signing.table
InternalHosts refile:/etc/opendkim/trusted.hosts
ExternalIgnoreList refile:/etc/opendkim/trusted.hosts
EOF
cat > /etc/opendkim/key.table <<EOF
${DKIM_SELECTOR}._domainkey.${MAIL_DOMAIN} ${MAIL_DOMAIN}:${DKIM_SELECTOR}:${DKIM_DIR}/${DKIM_SELECTOR}.private
EOF
cat > /etc/opendkim/signing.table <<EOF
*@${MAIL_DOMAIN} ${DKIM_SELECTOR}._domainkey.${MAIL_DOMAIN}
EOF
cat > /etc/opendkim/trusted.hosts <<EOF
127.0.0.1
localhost
EOF
chown root:opendkim /etc/opendkim.conf /etc/opendkim/key.table /etc/opendkim/signing.table /etc/opendkim/trusted.hosts
chmod 640 /etc/opendkim.conf /etc/opendkim/key.table /etc/opendkim/signing.table /etc/opendkim/trusted.hosts
if grep -q '^SOCKET=' /etc/default/opendkim; then
    sed -i 's|^SOCKET=.*|SOCKET="inet:8891@127.0.0.1"|' /etc/default/opendkim
else
    echo 'SOCKET="inet:8891@127.0.0.1"' >> /etc/default/opendkim
fi

cat > /etc/tmpfiles.d/opendkim.conf <<EOF
d /run/opendkim 0750 opendkim opendkim -
EOF
systemd-tmpfiles --create /etc/tmpfiles.d/opendkim.conf

postconf -e "myhostname = ${MAIL_HOSTNAME}"
postconf -e "myorigin = ${MAIL_DOMAIN}"
postconf -e "mydestination = ${MAIL_DOMAIN}, ${MAIL_HOSTNAME}, localhost.${MAIL_DOMAIN}, localhost"
postconf -e "home_mailbox = Maildir/"
postconf -e "smtpd_relay_restrictions = permit_mynetworks,reject_unauth_destination"
postconf -e "smtpd_recipient_restrictions = permit_mynetworks,reject_unauth_destination"
postconf -e "smtpd_tls_security_level = may"
postconf -e "relayhost ="
postconf -e "smtp_sasl_auth_enable = no"
postconf -e "smtp_tls_security_level = may"
postconf -e "inet_interfaces = all"
postconf -e "milter_default_action = accept"
postconf -e "non_smtpd_milters = inet:127.0.0.1:8891"
postconf -e "smtpd_milters = inet:127.0.0.1:8891"
install -d -o opendkim -g opendkim -m 0750 /run/opendkim
systemctl enable --now opendkim postfix
systemctl restart opendkim postfix

DKIM_VALUE=$(grep -o '"[^"]*"' "${DKIM_DIR}/${DKIM_SELECTOR}.txt" | sed 's/^"//;s/"$//' | tr -d '\n')
DNS_MX_RECORD="10 mail.${MAIL_DOMAIN}"
DNS_SPF_RECORD="v=spf1 ip4:${PUBLIC_IP} -all"
DNS_DKIM_RECORD="${DKIM_SELECTOR}._domainkey.${MAIL_DOMAIN} TXT ${DKIM_VALUE}"
DNS_DMARC_RECORD="v=DMARC1; p=none; rua=mailto:notification@freeforum24.pp.ua"

echo -e "${GREEN}Postfix отправляет напрямую; DKIM создан и подключён.${NC}"
echo -e "${YELLOW}Проверьте исходящий TCP/25 и PTR: ${PUBLIC_IP} → ${MAIL_HOSTNAME}.${NC}"
read -r -s -p "Cloudflare API token (Zone:Read + DNS:Edit): " CF_API_TOKEN
echo
if [ -z "${CF_API_TOKEN}" ]; then
    echo -e "${RED}Для создания почтовых DNS-записей нужен Cloudflare API token.${NC}"
    exit 1
fi
CF_CREDENTIALS_FILE="/root/.secrets/cloudflare-mail.ini"
install -d -m 700 /root/.secrets
printf 'dns_cloudflare_api_token = %s\n' "${CF_API_TOKEN}" > "${CF_CREDENTIALS_FILE}"
chmod 600 "${CF_CREDENTIALS_FILE}"
DNS_API_STATUS="не отправлены в Cloudflare"
if [ -n "${CF_API_TOKEN}" ]; then
    cf_call() {
        local method="$1" endpoint="$2" body="${3:-}"
        if [ -n "$body" ]; then
            curl -sS --max-time 30 -X "$method" "https://api.cloudflare.com/client/v4${endpoint}" \
                -H "Authorization: Bearer ${CF_API_TOKEN}" -H "Content-Type: application/json" --data "$body"
        else
            curl -sS --max-time 30 -X "$method" "https://api.cloudflare.com/client/v4${endpoint}" \
                -H "Authorization: Bearer ${CF_API_TOKEN}" -H "Content-Type: application/json"
        fi
    }
    cf_is_success() {
        printf '%s' "$1" | python3 -c 'import json,sys; print("yes" if json.load(sys.stdin).get("success") else "no")'
    }

    ZONE_RESPONSE=$(cf_call GET "/zones?name=freeforum24.pp.ua&status=active")
    if [ "$(cf_is_success "$ZONE_RESPONSE")" != "yes" ]; then
        echo -e "${RED}Cloudflare API не принял token или не смог прочитать зону.${NC}"
        exit 1
    fi
    CF_ZONE_ID=$(printf '%s' "$ZONE_RESPONSE" | python3 -c 'import json,sys; d=json.load(sys.stdin).get("result",[]); print(d[0].get("id","") if d else "")')
    if [ -z "$CF_ZONE_ID" ]; then
        echo -e "${RED}Зона freeforum24.pp.ua не найдена в Cloudflare.${NC}"
        exit 1
    fi

    cf_upsert_record() {
        local type="$1" name="$2" content="$3" proxied="${4:-false}" match_prefix="${5:-}" priority="${6:-}"
        local listing record_id payload response endpoint
        listing=$(cf_call GET "/zones/${CF_ZONE_ID}/dns_records?type=${type}&name=${name}")
        if [ "$(cf_is_success "$listing")" != "yes" ]; then
            echo -e "${RED}Не удалось прочитать DNS запись $name из Cloudflare.${NC}"
            return 1
        fi
        record_id=$(printf '%s' "$listing" | python3 -c 'import json,sys; d=json.load(sys.stdin).get("result",[]); p=sys.argv[1]; r=next((x for x in d if p and x.get("content","").startswith(p)), None) if p else (d[0] if d else None); print(r.get("id","") if r else "")' "$match_prefix")
        payload=$(python3 -c 'import json,sys; d={"type":sys.argv[1],"name":sys.argv[2],"content":sys.argv[3],"ttl":1}; d["proxied"]=sys.argv[4]=="true" if d["type"] in ("A","AAAA","CNAME") else None; d={k:v for k,v in d.items() if v is not None}; d["priority"]=int(sys.argv[5]) if d["type"]=="MX" else d.get("priority"); d={k:v for k,v in d.items() if v is not None}; print(json.dumps(d))' "$type" "$name" "$content" "$proxied" "$priority")
        if [ -n "$record_id" ]; then
            endpoint="/zones/${CF_ZONE_ID}/dns_records/$record_id"
            response=$(cf_call PUT "$endpoint" "$payload")
        else
            endpoint="/zones/${CF_ZONE_ID}/dns_records"
            response=$(cf_call POST "$endpoint" "$payload")
        fi
        if [ "$(cf_is_success "$response")" != "yes" ]; then
            echo -e "${RED}Cloudflare не создал/обновил $type $name.${NC}"
            printf '%s\n' "$response" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("errors",[]))'
            return 1
        fi
        echo -e "${GREEN}$type $name создана/обновлена.${NC}"
    }

    cf_upsert_record A "mail.freeforum24.pp.ua" "$PUBLIC_IP" false
    cf_upsert_record MX "freeforum24.pp.ua" "mail.freeforum24.pp.ua" false "" 10
    cf_upsert_record TXT "freeforum24.pp.ua" "$DNS_SPF_RECORD" false "v=spf1"
    cf_upsert_record TXT "mail._domainkey.freeforum24.pp.ua" "$DKIM_VALUE" false
    cf_upsert_record TXT "_dmarc.freeforum24.pp.ua" "$DNS_DMARC_RECORD" false
    DNS_API_STATUS="A, MX, SPF, DKIM и DMARC созданы/обновлены через Cloudflare API"
    unset CF_API_TOKEN
fi

echo -e "${YELLOW}Выпуск TLS сертификата для IMAP и веб-почты...${NC}"
certbot certonly --dns-cloudflare --dns-cloudflare-credentials "${CF_CREDENTIALS_FILE}" \
    --dns-cloudflare-propagation-seconds 60 --non-interactive --agree-tos \
    --email "${CERTBOT_EMAIL}" --cert-name "${MAIL_HOSTNAME}" \
    --deploy-hook "systemctl reload dovecot postfix" -d "${MAIL_HOSTNAME}"

MAIL_CERT_DIR="/etc/letsencrypt/live/${MAIL_HOSTNAME}"
cat > /etc/dovecot/conf.d/99-local-mail.conf <<EOF
protocols = imap
mail_location = maildir:~/Maildir
auth_username_format = %n
auth_mechanisms = plain login
disable_plaintext_auth = yes
ssl = required
ssl_min_protocol = TLSv1.2
ssl_cert = <${MAIL_CERT_DIR}/fullchain.pem
ssl_key = <${MAIL_CERT_DIR}/privkey.pem
EOF
postconf -e "smtpd_tls_cert_file = ${MAIL_CERT_DIR}/fullchain.pem"
postconf -e "smtpd_tls_key_file = ${MAIL_CERT_DIR}/privkey.pem"
postconf -e "smtpd_tls_auth_only = yes"
systemctl enable --now dovecot
systemctl restart dovecot postfix

cat > /etc/roundcube/config.inc.php <<'EOF'
<?php
$config = [];
include('/etc/roundcube/debian-db-roundcube.php');
$config['product_name'] = 'freeforum24 Webmail';
$config['imap_host'] = 'ssl://mail.freeforum24.pp.ua:993';
$config['smtp_host'] = 'localhost:25';
$config['smtp_user'] = '';
$config['smtp_pass'] = '';
$config['des_key'] = '__ROUNDCUBE_DES_KEY__';
$config['enable_installer'] = false;
EOF
sed -i "s|__ROUNDCUBE_DES_KEY__|${ROUNDCUBE_DES_KEY}|" /etc/roundcube/config.inc.php
chown root:www-data /etc/roundcube/config.inc.php
chmod 640 /etc/roundcube/config.inc.php
ln -sfn /var/lib/roundcube/public_html "${WEB_ROOT}/webmail"
echo -e "${GREEN}Почтовый ящик ${MAILBOX_EMAIL} готов; веб-почта: https://${DOMAIN}/webmail/${NC}"

# ==========================================================
#  13. Перезапуск служб + ИНСТРУКЦИЯ ПО УСТАНОВКЕ
# ==========================================================
echo -e "\n${YELLOW}[13/13] Проверка и запуск служб...${NC}"
nginx -t
systemctl restart php${PHP_VER}-fpm nginx mariadb redis-server vsftpd
systemctl enable php${PHP_VER}-fpm nginx mariadb redis-server vsftpd

echo -e "\n${YELLOW}⚠ Автоустановка через CLI не поддерживается в этой сборке XenForo.${NC}"
echo -e "${YELLOW}Используйте веб-установщик (это займет 1 минуту):${NC}"
echo -e "${YELLOW}  1. Откройте в браузере: https://${DOMAIN}/install/ (рекомендуется режим инкогнито)${NC}"
echo -e "${YELLOW}  2. Нажмите 'Use these values' (данные БД и Redis уже подставлены из config.php)${NC}"
echo -e "${YELLOW}  3. На шаге создания администратора введите:${NC}"
echo -e "${YELLOW}     - User name: ${XENFORO_ADMIN_USER}${NC}"
echo -e "${YELLOW}     - Password: ${XENFORO_ADMIN_PASS}${NC}"
echo -e "${YELLOW}     - Email: ${XENFORO_ADMIN_EMAIL}${NC}"
echo -e "${YELLOW}  4. После завершения установки обязательно удалите папку /install/${NC}"

# ==========================================================
#  Итог - СОХРАНЯЕМ ПАРОЛИ В ФАЙЛ
# ==========================================================
LOCAL_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "не определён")
CREDENTIALS_FILE="/var/www/${DOMAIN}/server_credentials_${DOMAIN}.txt"

cat > "$CREDENTIALS_FILE" <<EOF
╔════════════════════════════════════════════════════════════╗
║              ДАННЫЕ ДОСТУПА ДЛЯ ${DOMAIN}
╚════════════════════════════════════════════════════════════╝
Дата создания : $(date)
Сервер        : ${DOMAIN}
Local IP      : ${LOCAL_IP}
Public IP     : ${PUBLIC_IP}
Стек          : Nginx + PHP-FPM + Redis + MariaDB

┌────────────────────────────────────────────────────────────┐
│ 🌐 DNS ДЛЯ САЙТА
└────────────────────────────────────────────────────────────┘
A     @       → ${PUBLIC_IP}
A     www     → ${PUBLIC_IP} (если используется www)

┌────────────────────────────────────────────────────────────┐
│ ✉️ DNS ДЛЯ ПОЧТЫ notification@freeforum24.pp.ua
└────────────────────────────────────────────────────────────┘
A     mail    → ${PUBLIC_IP} (DNS only; SMTP host)
MX    @       → ${DNS_MX_RECORD}
TXT   @ SPF   → ${DNS_SPF_RECORD}
TXT   DKIM    → ${DNS_DKIM_RECORD}
TXT   _dmarc  → ${DNS_DMARC_RECORD}
Cloudflare   : ${DNS_API_STATUS}
PTR           : ${PUBLIC_IP} → mail.freeforum24.pp.ua (задаётся у хостера сервера)
MX направляет входящую почту на этот сервер; mailbox доступен по IMAP TLS 993.

┌────────────────────────────────────────────────────────────┐
│ ✉️ ПОЧТОВЫЙ ЯЩИК
└────────────────────────────────────────────────────────────┘
Адрес        : ${MAILBOX_EMAIL}
Пароль       : ${MAILBOX_PASS}
Веб-почта    : https://${DOMAIN}/webmail/
IMAP         : ${MAIL_HOSTNAME}:993 (TLS)
SMTP         : собственный Postfix на сервере

┌────────────────────────────────────────────────────────────┐
│ 🗄️  MYSQL / MARIADB
└────────────────────────────────────────────────────────────┘
Хост         : localhost
Порт         : 3306
База данных  : ${MYSQL_DB}
Пользователь : ${MYSQL_USER}
Пароль       : ${MYSQL_PASS}

┌────────────────────────────────────────────────────────────┐
│ 🧠 REDIS (Кэш)
└────────────────────────────────────────────────────────────┘
Хост         : 127.0.0.1
Порт         : 6379
Статус       : Подключен к XenForo (config.php)

┌────────────────────────────────────────────────────────────┐
│ 📊 PHPMYADMIN
└────────────────────────────────────────────────────────────┘
URL          : https://${DOMAIN}/phpmyadmin
Пользователь : ${MYSQL_USER}
Пароль       : ${MYSQL_PASS}

┌────────────────────────────────────────────────────────────┐
│ 🌐 XENFORO
└────────────────────────────────────────────────────────────┘
URL          : https://${DOMAIN}
Admin User   : ${XENFORO_ADMIN_USER}
Admin Pass   : ${XENFORO_ADMIN_PASS}
Admin Email  : ${XENFORO_ADMIN_EMAIL}

┌────────────────────────────────────────────────────────────┐
│ 📁 FTP
└────────────────────────────────────────────────────────────┘
Хост         : ${PUBLIC_IP}
Порт         : 21
Пользователь : ${FTP_USER}
Пароль       : ${FTP_PASS}
Режим        : Passive
Passive ports: ${PASV_MIN}-${PASV_MAX}

┌────────────────────────────────────────────────────────────┐
│ ⚠️  ВАЖНО
└────────────────────────────────────────────────────────────┘
• Храните этот файл в безопасном месте.
• Не передавайте его третьим лицам.
• После первой установки смените все пароли.
• После установки XenForo удалите директорию /install/.
==============================================================
EOF

chmod 600 "$CREDENTIALS_FILE"

# ==========================================================
#  ФИНАЛЬНОЕ СООБЩЕНИЕ
# ==========================================================
echo ""
echo -e "${GREEN}╔════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║              ✅ УСТАНОВКА ЗАВЕРШЕНА                      ║${NC}"
echo -e "${GREEN}╚════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${YELLOW}🌐 САЙТ / XENFORO${NC}"
echo -e "   URL: https://${DOMAIN}"
echo ""
echo -e "${YELLOW}🌐 DNS ЗАПИСИ${NC}"
echo -e "   A     @      -> ${PUBLIC_IP}"
echo -e "   A     www    -> ${PUBLIC_IP} (если используется)"
echo -e "   A     mail    -> ${PUBLIC_IP} (DNS only)"
echo -e "   MX    @       -> ${DNS_MX_RECORD}"
echo -e "   TXT   @ SPF   -> ${DNS_SPF_RECORD}"
echo -e "   TXT   DKIM    -> ${DNS_DKIM_RECORD}"
echo -e "   TXT   _dmarc  -> ${DNS_DMARC_RECORD}"
echo -e "   Cloudflare: ${DNS_API_STATUS}"
echo -e "   PTR: ${PUBLIC_IP} -> mail.freeforum24.pp.ua (настройте у хостера сервера)"
echo -e "   MX не создаётся для исходящей почты; он нужен для входящей."
echo ""
echo -e "${YELLOW}✉️ ПОЧТОВЫЙ ЯЩИК${NC}"
echo -e "   Адрес: ${MAILBOX_EMAIL}"
echo -e "   Пароль: ${MAILBOX_PASS}"
echo -e "   Веб-почта: https://${DOMAIN}/webmail/"
echo -e "   IMAP TLS: ${MAIL_HOSTNAME}:993"
echo ""
echo -e "${YELLOW}📊 PHPMYADMIN${NC}"
echo -e "   URL: https://${DOMAIN}/phpmyadmin"
echo ""
echo -e "${YELLOW}🗄️  MYSQL / MARIADB${NC}"
echo -e "   Порт: 3306"
echo -e "   База: ${MYSQL_DB}"
echo ""
echo -e "${YELLOW}🧠 REDIS${NC}"
echo -e "   Порт: 6379 (Используется для кэша XenForo)"
echo ""
echo -e "${YELLOW}📡 FTP${NC}"
echo -e "   Порт: 21"
echo -e "   Passive: ${PASV_MIN}-${PASV_MAX}"
echo ""
echo -e "${RED}╔════════════════════════════════════════════════════════════╗${NC}"
echo -e "${RED}║                 🔐 ДАННЫЕ ДОСТУПА                        ║${NC}"
echo -e "${RED}╚════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${YELLOW}🗄️  MYSQL / PHPMYADMIN${NC}"
echo -e "   ├─ Пользователь : ${MYSQL_USER}"
echo -e "   ├─ Пароль       : ${MYSQL_PASS}"
echo -e "   └─ База данных  : ${MYSQL_DB}"
echo ""
echo -e "${YELLOW}🌐 XENFORO ADMIN${NC}"
echo -e "   ├─ URL          : https://${DOMAIN}"
echo -e "   ├─ Пользователь : ${XENFORO_ADMIN_USER}"
echo -e "   ├─ Пароль       : ${XENFORO_ADMIN_PASS}"
echo -e "   └─ Email        : ${XENFORO_ADMIN_EMAIL}"
echo ""
echo -e "${YELLOW}📁 FTP${NC}"
echo -e "   ├─ Host         : ${PUBLIC_IP}"
echo -e "   ├─ Port         : 21"
echo -e "   ├─ User         : ${FTP_USER}"
echo -e "   ├─ Password     : ${FTP_PASS}"
echo -e "   └─ Mode         : Passive"
echo ""
echo -e "${YELLOW}💾 ФАЙЛ С ДАННЫМИ${NC}"
echo -e "   ${CREDENTIALS_FILE}"
echo ""
echo -e "${YELLOW}📝 ЕСЛИ CLI-УСТАНОВКА XENFORO НЕ ЗАВЕРШИЛАСЬ${NC}"
echo ""
echo -e "   ${GREEN}1.${NC} Откройте:"
echo -e "      https://${DOMAIN}/install/"
echo ""
echo -e "   ${GREEN}2.${NC} Откройте страницу в режиме ИНКОГНИТО."
echo ""
echo -e "   ${GREEN}3.${NC} Нажмите:"
echo -e "      ${YELLOW}Use these values${NC}"
echo ""
echo -e "   ${GREEN}4.${NC} Завершите установку XenForo."
echo ""
echo -e "   ${GREEN}5.${NC} После установки удалите:"
echo -e "      /install/"
echo ""
echo -e "${RED}╔════════════════════════════════════════════════════════════╗${NC}"
echo -e "${RED}║                    ⚠️  ВНИМАНИЕ                           ║${NC}"
echo -e "${RED}╚════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "   🔐 Все пароли сгенерированы автоматически."
echo -e "   💾 Данные сохранены в:"
echo -e "      ${CREDENTIALS_FILE}"
echo ""
echo -e "   📦 Скопируйте файл в безопасное место."
echo -e "   🔄 После установки смените пароли."
echo -e "   🗑️  Не оставляйте файл с паролями в доступном месте."
echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}              🎉 ГОТОВО! УДАЧНОЙ РАБОТЫ!                  ${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo ""

cat "$CREDENTIALS_FILE"
