#!/bin/bash
# provision.sh — Instalación automática del servidor Flask + PostgreSQL
set -e

echo "========================================"
echo " Actualizando sistema..."
echo "========================================"
apt-get update -y
apt-get upgrade -y

echo "========================================"
echo " Instalando Python 3, pip y venv..."
echo "========================================"
apt-get install -y python3 python3-pip python3-venv

echo "========================================"
echo " Instalando PostgreSQL..."
echo "========================================"
apt-get install -y postgresql postgresql-contrib

systemctl enable postgresql
systemctl start postgresql

echo "========================================"
echo " Creando base de datos y usuario..."
echo "========================================"
sudo -u postgres psql <<EOF
DO \$\$
BEGIN
   IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'sensoruser') THEN
      CREATE USER sensoruser WITH PASSWORD 'sensorpass123';
   END IF;
END
\$\$;

SELECT 'CREATE DATABASE sensordb OWNER sensoruser'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'sensordb')\gexec

GRANT ALL PRIVILEGES ON DATABASE sensordb TO sensoruser;
EOF

echo "========================================"
echo " Configurando entorno virtual Python..."
echo "========================================"
cd /home/vagrant/app

python3 -m venv venv
source venv/bin/activate

pip install --upgrade pip
pip install -r requirements.txt

deactivate

chown -R vagrant:vagrant /home/vagrant/app

echo "========================================"
echo " Configurando systemd service..."
echo "========================================"
cat > /etc/systemd/system/sensordash.service <<SERVICE
[Unit]
Description=Flask Sensor Dashboard
After=network.target postgresql.service

[Service]
User=vagrant
WorkingDirectory=/home/vagrant/app
ExecStart=/home/vagrant/app/venv/bin/python3 app.py
Restart=always
RestartSec=3
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=multi-user.target
SERVICE

systemctl daemon-reload
systemctl enable sensordash

echo "========================================"
echo " Provisioning completado!"
echo " Iniciar: sudo systemctl start sensordash"
echo " Dashboard: http://localhost:8000"
echo "========================================"
