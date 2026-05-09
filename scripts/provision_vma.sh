#!/bin/bash
# provision_vma.sh — VM-A: LXD con web-server (Flask) + bd-container (MySQL)
set -e

echo "========================================"
echo " VM-A: Instalando LXD..."
echo "========================================"

apt-get update -y
apt-get install -y snapd
snap install lxd || snap refresh lxd
usermod -aG lxd vagrant

# Inicializar LXD con configuración automática (compatible con VirtualBox)
/snap/bin/lxd init --auto 2>/dev/null || true
/snap/bin/lxd waitready --timeout=60

echo "========================================"
echo " Lanzando contenedores LXD..."
echo "========================================"
/snap/bin/lxc launch ubuntu:22.04 bd-container < /dev/null
/snap/bin/lxc launch ubuntu:22.04 web-server < /dev/null

echo "Esperando que los contenedores obtengan IPs (30s)..."
sleep 30

# ── bd-container: MySQL ───────────────────────────────────────────────────────
echo "========================================"
echo " Configurando MySQL en bd-container..."
echo "========================================"

/snap/bin/lxc exec bd-container -- bash -c "apt-get update -y && apt-get install -y mysql-server"

# Permitir conexiones remotas
/snap/bin/lxc exec bd-container -- bash -c \
  "sed -i 's/^bind-address.*/bind-address = 0.0.0.0/' /etc/mysql/mysql.conf.d/mysqld.cnf"

/snap/bin/lxc exec bd-container -- systemctl restart mysql
sleep 5

# Crear base de datos y usuario con acceso remoto
/snap/bin/lxc exec bd-container -- mysql -e "CREATE DATABASE IF NOT EXISTS sensordb CHARACTER SET utf8mb4;"
/snap/bin/lxc exec bd-container -- mysql -e \
  "CREATE USER IF NOT EXISTS 'sensoruser'@'%' IDENTIFIED WITH mysql_native_password BY 'sensorpass123';"
/snap/bin/lxc exec bd-container -- mysql -e \
  "GRANT ALL PRIVILEGES ON sensordb.* TO 'sensoruser'@'%';"
/snap/bin/lxc exec bd-container -- mysql -e "FLUSH PRIVILEGES;"

# Obtener IP del bd-container en la red LXD
BD_IP=$(/snap/bin/lxc exec bd-container -- hostname -I | awk '{print $1}')
echo "bd-container IP: $BD_IP"

# Exponer MySQL al exterior de la VM (para que VM-B pueda conectarse)
/snap/bin/lxc config device add bd-container mysql-proxy proxy \
  listen=tcp:0.0.0.0:3306 \
  connect=tcp:${BD_IP}:3306

# ── web-server: Flask ─────────────────────────────────────────────────────────
echo "========================================"
echo " Configurando Flask en web-server..."
echo "========================================"

/snap/bin/lxc exec web-server -- bash -c \
  "apt-get update -y && apt-get install -y python3 python3-pip python3-venv"

# Copiar archivos de la app al contenedor
/snap/bin/lxc file push -r /home/vagrant/app/ web-server/home/ubuntu/

# Crear .env apuntando al bd-container
/snap/bin/lxc exec web-server -- bash -c "cat > /home/ubuntu/app/.env << EOF
DB_USER=sensoruser
DB_PASSWORD=sensorpass123
DB_HOST=${BD_IP}
DB_PORT=3306
DB_NAME=sensordb
ESP32_IP=192.168.1.26
DEVICE_ID=ESP32-CAM-VM-A
LOCATION=Invernadero - Planta Baja
POLL_INTERVAL_SECONDS=10
ENABLE_POLLING=true
EOF"

# Instalar dependencias Python
/snap/bin/lxc exec web-server -- bash -c \
  "cd /home/ubuntu/app && python3 -m venv venv && ./venv/bin/pip install --upgrade pip && ./venv/bin/pip install -r requirements.txt"

# Crear servicio systemd dentro del contenedor
/snap/bin/lxc exec web-server -- bash -c "cat > /etc/systemd/system/sensordash.service << 'EOF'
[Unit]
Description=Flask Sensor Dashboard (VM-A)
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

# Exponer Flask al exterior de la VM
WEB_IP=$(/snap/bin/lxc exec web-server -- hostname -I | awk '{print $1}')
echo "web-server IP: $WEB_IP"

/snap/bin/lxc config device add web-server flask-proxy proxy \
  listen=tcp:0.0.0.0:5000 \
  connect=tcp:${WEB_IP}:5000

echo "========================================"
echo " VM-A lista:"
echo "   Flask  → http://192.168.56.20:5000"
echo "   MySQL  → 192.168.56.20:3306"
echo "========================================"
