#!/bin/bash
set -e
source aws/aws-resources.env 2>/dev/null || { echo "ERROR: ejecuta primero deploy.sh"; exit 1; }

echo "=== Actualizando infraestructura AWS para MQTT stack ==="

# 1. Asignar Elastic IP a EC2-1 (el broker MQTT vive aqui)
echo "[1/4] Asignando Elastic IP..."
ALLOC_ID=$(aws ec2 allocate-address --domain vpc \
  --query 'AllocationId' --output text)
aws ec2 associate-address \
  --instance-id "$EC2_1" \
  --allocation-id "$ALLOC_ID"
ELASTIC_IP=$(aws ec2 describe-addresses \
  --allocation-ids "$ALLOC_ID" \
  --query 'Addresses[0].PublicIp' --output text)
echo "ELASTIC_IP=$ELASTIC_IP" >> aws/aws-resources.env
echo "[1/4] Elastic IP: $ELASTIC_IP"

# 2. Abrir puertos en Security Group de EC2
echo "[2/4] Abriendo puertos MQTT/InfluxDB/Grafana en Security Group..."
for PORT in 1883 8086 3000; do
  aws ec2 authorize-security-group-ingress \
    --group-id "$EC2_SG" \
    --protocol tcp \
    --port "$PORT" \
    --cidr 0.0.0.0/0 2>/dev/null \
    && echo "  Puerto $PORT abierto" \
    || echo "  Puerto $PORT ya existia"
done
echo "[2/4] Puertos abiertos"

# 3. Generar contrasena MQTT y archivo passwd de Mosquitto
echo "[3/4] Configurando credenciales MQTT..."
MQTT_USER="sensoruser"
MQTT_PASS="Sensor2024!"
echo "MQTT_USER=$MQTT_USER"  >> aws/aws-resources.env
echo "MQTT_PASS=$MQTT_PASS"  >> aws/aws-resources.env
echo "[3/4] Credenciales MQTT guardadas en aws-resources.env"

# 4. Mostrar resumen
echo ""
echo "=== RESUMEN ==="
echo "Elastic IP (broker MQTT): $ELASTIC_IP"
echo "Puerto MQTT: 1883"
echo "Puerto InfluxDB: 8086"
echo "Puerto Grafana: 3000"
echo ""
echo "Siguiente paso: TAREA M2 -- actualizar docker-compose y redesplegar"
