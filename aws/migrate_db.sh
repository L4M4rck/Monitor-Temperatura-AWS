#!/bin/bash
# migrate_db.sh — Exporta datos de la VM local (Vagrant/LXD) e importa en RDS
#
# Esto permite llevar el historial del ESP32 al servidor AWS.
# Ejecutar DESPUÉS de deploy.sh (necesita RDS_ENDPOINT en aws-resources.env)

set -e

STATE_FILE="aws-resources.env"
if [ ! -f "$STATE_FILE" ]; then
  echo "❌ No se encontró $STATE_FILE. Ejecuta deploy.sh primero."
  exit 1
fi
source $STATE_FILE

DUMP_FILE="sensor_dump_$(date +%Y%m%d_%H%M%S).sql"

echo "=============================================="
echo " Migración de datos: VM local → RDS AWS"
echo "=============================================="
echo " RDS destino: $RDS_ENDPOINT"
echo ""

# ── Paso 1: Exportar desde MySQL en la VM Vagrant ────────────────────────────
echo "[1/3] Exportando datos desde VM local (bd-container en Vagrant)..."
echo "  Esto require que la VM vm-a esté corriendo (vagrant up vm-a)"

# Obtener la IP del bd-container dentro de la VM
BD_CONTAINER_IP=$(vagrant ssh vm-a -c \
  "sudo /snap/bin/lxc exec bd-container -- hostname -I | awk '{print \$1}'" 2>/dev/null | tr -d '\r')

if [ -z "$BD_CONTAINER_IP" ]; then
  echo "  ❌ No se pudo conectar a la VM local. ¿Está corriendo vagrant?"
  echo "     Ejecuta: vagrant up vm-a"
  exit 1
fi

echo "  bd-container IP: $BD_CONTAINER_IP"

# Ejecutar mysqldump dentro del contenedor LXD
vagrant ssh vm-a -c \
  "sudo /snap/bin/lxc exec bd-container -- mysqldump -u ${DB_APP_USER} -p${DB_APP_PASS} ${DB_NAME} sensor_readings" \
  > $DUMP_FILE 2>/dev/null

ROWS=$(grep -c "INSERT INTO" $DUMP_FILE 2>/dev/null || echo "0")
echo "  ✅ Exportado: $DUMP_FILE (~$ROWS bloques INSERT)"

# ── Paso 2: Verificar conexión a RDS ────────────────────────────────────────
echo "[2/3] Verificando acceso a RDS..."
echo "  ⚠️  RDS está en subred privada. Necesitamos tunel via EC2-1."
echo "  Creando tunel SSH: localhost:3307 → $RDS_ENDPOINT:3306 via $EC2_1_IP"

# Abrir tunel en background
ssh -i ${KEY_NAME}.pem \
  -L 3307:${RDS_ENDPOINT}:3306 \
  -o StrictHostKeyChecking=no \
  -o ServerAliveInterval=10 \
  -N ubuntu@${EC2_1_IP} &
TUNNEL_PID=$!
echo "  Tunel PID: $TUNNEL_PID"
sleep 5

# Verificar tunel
if ! mysql -h 127.0.0.1 -P 3307 \
  -u ${DB_APP_USER} -p${DB_APP_PASS} \
  -e "SELECT 1" 2>/dev/null; then
  echo "  ❌ No se pudo conectar via tunel. Verifica que el EC2 está corriendo."
  kill $TUNNEL_PID 2>/dev/null
  exit 1
fi
echo "  ✅ Tunel activo"

# ── Paso 3: Importar a RDS ───────────────────────────────────────────────────
echo "[3/3] Importando datos a RDS..."

mysql -h 127.0.0.1 -P 3307 \
  -u ${DB_APP_USER} -p${DB_APP_PASS} \
  ${DB_NAME} < $DUMP_FILE

# Verificar conteo
TOTAL=$(mysql -h 127.0.0.1 -P 3307 \
  -u ${DB_APP_USER} -p${DB_APP_PASS} \
  ${DB_NAME} \
  -e "SELECT COUNT(*) FROM sensor_readings;" \
  --skip-column-names 2>/dev/null)

echo "  ✅ Migración completa: $TOTAL registros en RDS"

# Cerrar tunel
kill $TUNNEL_PID 2>/dev/null

echo ""
echo "=============================================="
echo " ✅ Migración exitosa"
echo " Abre el dashboard para verificar los datos:"
echo " http://${ALB_DNS}"
echo "=============================================="
