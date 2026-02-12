#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash <(curl -fsSL ...)"
  exit 1
fi

echo "== oremov installer (no Docker) =="

read -rp "Panel domain (e.g. panel.example.com): " PANEL_DOMAIN
read -rp "Panel HTTPS port (default 8443): " PANEL_PORT
PANEL_PORT="${PANEL_PORT:-8443}"

read -rp "Admin username: " ADMIN_USER
read -rsp "Admin password: " ADMIN_PASS
echo ""

read -rp "OpenVPN/AnyConnect public hostname (IP or dns): " VPN_HOST

echo "== Update packages =="
apt-get update -y

echo "== Install dependencies =="
apt-get install -y curl ca-certificates ufw \
  openvpn easy-rsa ocserv apache2-utils \
  python3 python3-venv python3-pip

echo "== Install Caddy =="
apt-get install -y debian-keyring debian-archive-keyring apt-transport-https gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | tee /etc/apt/sources.list.d/caddy-stable.list
apt-get update -y
apt-get install -y caddy

echo "== Setup OpenVPN (Easy-RSA) =="
install -d /etc/openvpn/server/easy-rsa
cp -r /usr/share/easy-rsa/* /etc/openvpn/server/easy-rsa/
cd /etc/openvpn/server/easy-rsa

if [[ ! -d pki ]]; then
  ./easyrsa init-pki
  yes "" | ./easyrsa build-ca nopass
  ./easyrsa gen-dh
  ./easyrsa build-server-full server nopass
  ./easyrsa gen-crl
fi

install -d /etc/openvpn/server/pki
cp pki/ca.crt pki/dh.pem pki/crl.pem /etc/openvpn/server/pki/
cp pki/issued/server.crt /etc/openvpn/server/pki/
cp pki/private/server.key /etc/openvpn/server/pki/

cat > /etc/openvpn/server/server.conf <<EOF
port 1194
proto udp
dev tun
user nobody
group nogroup
persist-key
persist-tun

ca /etc/openvpn/server/pki/ca.crt
cert /etc/openvpn/server/pki/server.crt
key /etc/openvpn/server/pki/server.key
dh /etc/openvpn/server/pki/dh.pem
crl-verify /etc/openvpn/server/pki/crl.pem

server 10.8.0.0 255.255.255.0
topology subnet
keepalive 10 120
cipher AES-256-GCM
ncp-ciphers AES-256-GCM:AES-128-GCM
auth SHA256
verb 3

push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 8.8.8.8"
EOF

systemctl enable --now openvpn-server@server

echo "== Setup ocserv (AnyConnect) =="
install -d /etc/ocserv
touch /etc/ocserv/ocpasswd

sed -i 's/^#\?tcp-port =.*/tcp-port = 443/' /etc/ocserv/ocserv.conf
sed -i 's/^#\?udp-port =.*/udp-port = 443/' /etc/ocserv/ocserv.conf
sed -i 's/^#\?auth =.*/auth = "plain[passwd=\/etc\/ocserv\/ocpasswd]"/' /etc/ocserv/ocserv.conf

# MVP: self-signed for ocserv (upgrade later to Let's Encrypt)
if [[ ! -f /etc/ocserv/server-key.pem ]]; then
  openssl req -x509 -newkey rsa:2048 -keyout /etc/ocserv/server-key.pem -out /etc/ocserv/server-cert.pem -days 3650 -nodes \
    -subj "/CN=${VPN_HOST}"
fi
sed -i 's/^#\?server-cert =.*/server-cert = \/etc\/ocserv\/server-cert.pem/' /etc/ocserv/ocserv.conf
sed -i 's/^#\?server-key =.*/server-key = \/etc\/ocserv\/server-key.pem/' /etc/ocserv/ocserv.conf

systemctl enable --now ocserv

echo "== Install oremov panel API =="
install -d /opt/oremov
cp -r panel/* /opt/oremov/

python3 -m venv /opt/oremov/venv
/opt/oremov/venv/bin/pip install --upgrade pip
/opt/oremov/venv/bin/pip install -r /opt/oremov/requirements.txt

# systemd service
sed "s/{{ADMIN_USER}}/${ADMIN_USER}/g; s/{{ADMIN_PASS}}/${ADMIN_PASS}/g" systemd/vpn-panel.service.template > /etc/systemd/system/oremov.service
systemctl daemon-reload
systemctl enable --now oremov

# caddyfile
sed "s/{{PANEL_DOMAIN}}/${PANEL_DOMAIN}/g; s/{{PANEL_PORT}}/${PANEL_PORT}/g" caddy/Caddyfile.template > /etc/caddy/Caddyfile
systemctl restart caddy

echo "== Firewall =="
ufw allow 80/tcp
ufw allow "${PANEL_PORT}/tcp"
ufw allow 443/tcp
ufw allow 443/udp
ufw allow 1194/udp
ufw --force enable

echo ""
echo "DONE ✅"
echo "Panel (API): https://${PANEL_DOMAIN}:${PANEL_PORT}/health"
echo "OpenVPN: ${VPN_HOST}:1194/udp"
echo "AnyConnect: ${VPN_HOST}:443"

