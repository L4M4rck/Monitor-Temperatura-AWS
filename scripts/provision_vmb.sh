#!/bin/bash
# provision_vmb.sh — VM-B: LXD con web-server (Flask), conecta a MySQL en VM-A
set -e

VMA_IP="192.168.56.20"   # IP de VM-A (expone MySQL en :3306)

echo "========================================"
echo " VM-B: Instalando LXD..."
echo "========================================"

apt-get update -y
apt-get install -y snapd
snap install lxd || snap refresh lxd
usermod -aG lxd vagrant

/snap/bin/lxd init --auto 2>/dev/null || true
/snap/bin/lxd waitready --timeout=60

echo "========================================"
echo " Lanzando contenedor web-server en VM-B..."
echo "========================================"
/snap/bin/lxc launch ubuntu:22.04 web-server < /dev/null

echo "Esperando IP del contenedor (30s)..."
sleep 30

# ── web-server: Flask ─────────────────────────────────────────────────────────
/snap/bin/lxc exec web-server -- bash -c \
  "apt-get update -y && apt-get install -y python3 python3-pip python3-venv"

# Copiar archivos de la app
/snap/bin/lxc file push -r /home/vagrant/app/ web-server/home/ubuntu/

# .env apuntando al MySQL de VM-A
/snap/bin/lxc exec web-server -- bash -c "cat > /home/ubuntu/app/.env << EOF
DB_USER=sensoruser
DB_PASSWORD=sensorpass123
DB_HOST=${VMA_IP}
DB_PORT=3306
DB_NAME=sensordb
ESP32_IP=192.168.1.26
DEVICE_ID=ESP32-CAM-VM-B
LOCATION=Invernadero - Planta Baja
POLL_INTERVAL_SECONDS=0
ENABLE_POLLING=false
EOF"

# VM-B no hace polling: solo lee de la BD compartida en VM-A
# El polling lo hace exclusivamente VM-A para evitar lecturas duplicadas.

/snap/bin/lxc exec web-server -- bash -c \
  "cd /home/ubuntu/app && python3 -m venv venv && ./venv/bin/pip install --upgrade pip && ./venv/bin/pip install -r requirements.txt"

/snap/bin/lxc exec web-server -- bash -c "cat > /etc/systemd/system/sensordash.service << 'EOF'
[Unit]
Description=Flask Sensor Dashboard (VM-B)
After=network.target

[Service]
User=ubuntu
WorkingDirectory=/home/ubuntu/app
ExecStart=/home/ubuntu/app/venv/bin/python3 app.py
Restart=always
RestartSec=3
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=multi-user.target
EOF"

/snap/bin/lxc exec web-server -- systemctl daemon-reload
/snap/bin/lxc exec web-server -- systemctl enable sensordash
/snap/bin/lxc exec web-server -- systemctl start sensordash

WEB_IP=$(/snap/bin/lxc exec web-server -- hostname -I | awk '{print $1}')
echo "web-server IP: $WEB_IP"

/snap/bin/lxc config device add web-server flask-proxy proxy \
  listen=tcp:0.0.0.0:5000 \
  connect=tcp:${WEB_IP}:5000

echo "========================================"
echo " VM-B lista:"
echo "   Flask → http://192.168.56.21:5000"
echo "   MySQL → remoto en VM-A (${VMA_IP}:3306)"
echo "========================================"
