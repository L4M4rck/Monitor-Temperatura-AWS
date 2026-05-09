# CLAUDE.md — Sensor Dashboard IoT

## Objetivo

Dashboard web en tiempo real de temperatura/humedad de un invernadero.
ESP32-CAM con DHT11 → Flask (Docker) → MySQL → HAProxy/ALB.

---

## PARTE 1 — Servidor local (Vagrant + LXD)

### Arquitectura local

```
Cliente → http://localhost:8080
  VIP 192.168.56.100 (Keepalived)
    ├── LB1 192.168.56.10 (HAProxy master)
    └── LB2 192.168.56.11 (HAProxy backup)
          ↓ balance roundrobin
  VM-A 192.168.56.20          VM-B 192.168.56.21
  ├── [LXD] web-server Flask  └── [LXD] web-server Flask
  └── [LXD] bd-container MySQL    (conecta a MySQL en VM-A)
```

**ESP32-CAM:** 192.168.1.26 — expone `GET /datos` → `{"temperatura":X,"humedad":X,"valido":true}`
**Solo VM-A hace polling.** VM-B es solo lectura (ENABLE_POLLING=false).

### Estado de archivos locales

| Archivo                   | Estado   |
|---------------------------|----------|
| Vagrantfile               | ✅ Listo  |
| scripts/provision_lb.sh   | ✅ Listo  |
| scripts/provision_vma.sh  | ✅ Listo  |
| scripts/provision_vmb.sh  | ✅ Listo  |
| app/app.py                | ✅ Listo  |
| app/database.py           | ✅ Listo  |
| app/models.py             | ✅ Listo  |
| app/templates/index.html  | ✅ Listo  |
| app/requirements.txt      | ✅ Listo  |
| app/Dockerfile            | ✅ Listo  |
| app/docker-compose.yml    | ✅ Listo  |

### Tareas locales

#### TAREA L1 — Verificar prerequisitos
```bash
vagrant --version && VBoxManage --version
curl http://192.168.1.26/datos
```

#### TAREA L2 — Levantar VMs (en este orden)
```bash
vagrant destroy -f
vagrant up vm-a          # ~15 min — LXD descarga imagen Ubuntu
vagrant up vm-b          # ~10 min — esperar que vm-a tenga MySQL
vagrant up lb1 lb2       # ~3 min
```

#### TAREA L3 — Verificar sistema local
```bash
vagrant status
curl http://localhost:8080/api/status
sleep 15 && curl http://localhost:8080/api/latest
```

#### TAREA L4 — Prueba de failover HAProxy
```bash
# Bajar Flask en VM-A y verificar que VM-B sigue respondiendo
vagrant ssh vm-a -c "sudo /snap/bin/lxc exec web-server -- systemctl stop sensordash"
sleep 5 && curl http://localhost:8080/api/status
vagrant ssh vm-a -c "sudo /snap/bin/lxc exec web-server -- systemctl start sensordash"
```

---

## PARTE 2 — AWS (2 EC2 + ALB + RDS)

### Arquitectura AWS

```
Internet
    │
    ▼  http://<ALB_DNS>
Application Load Balancer (público, us-east-1)
    │   ↓ balance roundrobin + health check /api/status
    ├── EC2-1 (us-east-1a, subred pública 10.0.1.0/24)
    │   └── Docker: Flask app (ENABLE_POLLING=false)
    └── EC2-2 (us-east-1b, subred pública 10.0.2.0/24)
        └── Docker: Flask app (ENABLE_POLLING=false)
                │
                ▼  MySQL 3306 (solo accesible desde EC2)
          RDS MySQL 8.0 (subred privada 10.0.3.0/24 + 10.0.4.0/24)
```

**⚠️ Nota ESP32:** El ESP32 está en red local (192.168.1.26) y no es accesible
desde internet. Por eso ENABLE_POLLING=false en AWS. Los datos se cargan
mediante la migración de la BD local con `migrate_db.sh`.

### Estructura de archivos AWS

```
aws/
├── deploy.sh        ← Crea toda la infraestructura (VPC, EC2, RDS, ALB)
├── verify.sh        ← Verifica que todo funciona
├── migrate_db.sh    ← Exporta datos de VM local e importa a RDS
└── cleanup.sh       ← ⚠️ Destruye todos los recursos AWS
```

### Tareas AWS (ejecutar en orden)

#### TAREA A1 — Configurar AWS CLI

**Si AWS CLI no está instalado:**
```bash
# Linux/WSL
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip && sudo ./aws/install

# Verificar
aws --version
```

**Configurar credenciales:**
```bash
aws configure
# AWS Access Key ID:     → pegar el Access Key del usuario IAM
# AWS Secret Access Key: → pegar el Secret Key
# Default region:        → us-east-1
# Default output format: → json
```

Para obtener las credenciales: AWS Console → IAM → Users → tu usuario → Security credentials → Create access key.

Verificar que funciona:
```bash
aws sts get-caller-identity
```
Debe mostrar el Account ID y el ARN del usuario.

#### TAREA A2 — Verificar permisos IAM necesarios

El usuario IAM necesita estos permisos (o AdministratorAccess para el proyecto):
- AmazonEC2FullAccess
- AmazonRDSFullAccess
- AmazonS3FullAccess
- ElasticLoadBalancingFullAccess
- IAMFullAccess

```bash
aws iam get-user
aws ec2 describe-regions --region us-east-1 --output text
```

#### TAREA A3 — Desplegar infraestructura

```bash
cd aws
chmod +x deploy.sh verify.sh migrate_db.sh cleanup.sh
bash deploy.sh
```

Tiempo estimado: **20-25 minutos** (la mayor parte la toma RDS ~10 min).

El script crea automáticamente:
- VPC 10.0.0.0/16 con 2 subnets públicas y 2 privadas
- Internet Gateway + rutas
- Security Groups (ALB, EC2, RDS)
- Key pair SSH (sensor-iot-key.pem)
- IAM role para que EC2 lea de S3
- S3 bucket con el código de la app
- RDS MySQL 8.0 en subred privada
- 2 EC2 Ubuntu 22.04 con Docker Compose
- Application Load Balancer

Al finalizar muestra:
```
✅ DESPLIEGUE COMPLETADO
Dashboard : http://<ALB_DNS>
EC2-1     : http://<IP>:5000
EC2-2     : http://<IP>:5000
```

#### TAREA A4 — Verificar despliegue

Esperar 5 minutos después de que termine deploy.sh (Docker Compose necesita
tiempo para construir la imagen en las EC2).

```bash
bash verify.sh
```

Todos los checks deben mostrar ✅. Si algún Flask no responde, revisar logs:
```bash
source aws-resources.env
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs --tail=30'
```

#### TAREA A5 — Migrar datos de la VM local a RDS

Esto lleva el historial del ESP32 al servidor AWS.
Requiere que la VM local (vm-a) esté corriendo.

```bash
# Asegurarse de que la VM está corriendo
vagrant up vm-a

# Ejecutar migración
bash aws/migrate_db.sh
```

#### TAREA A6 — Verificar datos en el dashboard AWS

```bash
source aws/aws-resources.env
curl http://${ALB_DNS}/api/status
curl http://${ALB_DNS}/api/latest
echo "Dashboard: http://${ALB_DNS}"
```

#### TAREA A7 — Prueba de failover ALB

```bash
source aws/aws-resources.env

# Verificar estado de los targets
aws elbv2 describe-target-health --target-group-arn $TG_ARN

# Parar Docker en EC2-1 y verificar que ALB redirige a EC2-2
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose stop'
sleep 10
curl http://${ALB_DNS}/api/status   # Debe responder desde EC2-2

# Restaurar
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose start'
```

---

## Troubleshooting

### Logs Docker en EC2
```bash
source aws/aws-resources.env
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} 'cd /home/ubuntu/app && docker compose logs -f'
```

### Reiniciar Docker Compose en EC2
```bash
source aws/aws-resources.env
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose restart'
```

### Ver user-data logs (script de arranque EC2)
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} 'cat /var/log/cloud-init-output.log'
```

### EC2 no responde después de 10 min
El user-data puede haber fallado. Revisar:
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} 'tail -50 /var/log/cloud-init-output.log'
```

### Flask no conecta a RDS
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  "mysql -h ${RDS_ENDPOINT} -u sensoruser -psensorpass123 -e 'SHOW TABLES FROM sensordb;'"
```

### Conectar a RDS directamente (via tunel SSH)
```bash
source aws/aws-resources.env
ssh -i sensor-iot-key.pem -L 3307:${RDS_ENDPOINT}:3306 ubuntu@${EC2_1_IP} -N &
mysql -h 127.0.0.1 -P 3307 -u admin -pSensorAdmin2024! sensordb
```

### Eliminar todo y empezar de cero
```bash
bash aws/cleanup.sh
bash aws/deploy.sh
```

---

## Endpoints API Flask

| Ruta                         | Descripción                           |
|------------------------------|---------------------------------------|
| GET /                        | Dashboard web                         |
| GET /api/status              | Estado del servidor                   |
| GET /api/latest              | Última lectura                        |
| GET /api/historico?horas=N   | Historial (1, 6, 24, 168)             |
| GET /api/estadisticas?horas=N| Promedios, max, min                   |
| GET /api/registros?page=N    | Tabla paginada de registros           |
| GET /api/export              | Descarga CSV                          |

---

## Variables de entorno por entorno

| Variable        | VM-A (local) | VM-B (local) | EC2-1 (AWS) | EC2-2 (AWS) |
|-----------------|--------------|--------------|-------------|-------------|
| DB_HOST         | bd-container IP | 192.168.56.20 | RDS endpoint | RDS endpoint |
| ENABLE_POLLING  | true         | false        | false       | false       |
| DEVICE_ID       | ESP32-CAM-VM-A | ESP32-CAM-VM-B | ESP32-EC2-1 | ESP32-EC2-2 |

---

## PARTE 3 — MQTT + InfluxDB + Grafana

### ⚠️ Contexto importante — leer antes de ejecutar cualquier tarea

**La infraestructura AWS YA ESTÁ DESPLEGADA Y FUNCIONANDO.** No crear nada desde cero.

Estado actual de AWS:
- ✅ AWS CLI configurado y autenticado (`aws sts get-caller-identity` funciona)
- ✅ VPC, subnets, Internet Gateway creados (ver `aws/aws-resources.env`)
- ✅ EC2-1 y EC2-2 corriendo Ubuntu 22.04 con Docker Compose
- ✅ RDS MySQL 8.0 activo con datos del sensor
- ✅ Application Load Balancer activo apuntando a los dos EC2
- ✅ Flask app (`sensordash`) corriendo en ambos EC2
- ✅ SSH key en `aws/sensor-iot-key.pem`

**Variables de entorno de AWS:** todas están en `aws/aws-resources.env`. Siempre
hacer `source aws/aws-resources.env` antes de cualquier comando AWS o SSH.

**EC2-1 es donde vivirá el broker MQTT** (único nodo con Elastic IP).
EC2-2 sigue siendo solo Flask (no necesita cambios para PARTE 3).

**No ejecutar** `deploy.sh` ni `cleanup.sh`. Solo usar los scripts de PARTE 3.

---

### Objetivo de la parte 3

Agregar un stack de telemetría IoT profesional al proyecto:
- **Mosquitto** (broker MQTT con auth) recibe datos del ESP32
- **mqtt-bridge** (Python) suscribe al broker y escribe en InfluxDB
- **InfluxDB 2.x** (time-series DB) almacena las lecturas de sensores
- **Grafana** (visualización) muestra dashboards y envía alertas

### Arquitectura PARTE 3

```
ESP32 (DHT11) — GPIO 15
  │  MQTT publish port 1883
  │  Topic: invernadero1/temperatura
  │  Topic: invernadero1/humedad
  ▼
Mosquitto Broker  ←──── Elastic IP (puerto 1883 abierto en SG)
  │  subscribe invernadero1/#
  ▼
mqtt-bridge (Python: paho-mqtt → InfluxDB write API)
  │  write measurement "sensor_data"
  ▼
InfluxDB 2.x  (puerto 8086)
  │  query via Flux
  ▼
Grafana  (puerto 3000)
  ├── Dashboard: temperatura / humedad en tiempo real
  └── Alertas: temp > 35 °C o humedad < 30 % → notificación
```

### Estructura de archivos a crear (Claude Code debe crearlos)

```
app/
├── docker-compose.yml          ← MODIFICAR: agregar mosquitto, influxdb, grafana, mqtt-bridge
├── .env                        ← MODIFICAR: agregar variables InfluxDB y MQTT
├── mosquitto/
│   ├── mosquitto.conf          ← CREAR
│   └── passwd                  ← CREAR (con mosquitto_passwd o texto plano hasheado)
├── mqtt_bridge/
│   ├── bridge.py               ← CREAR
│   ├── requirements.txt        ← CREAR
│   └── Dockerfile              ← CREAR
└── grafana/
    └── provisioning/
        ├── datasources/
        │   └── influxdb.yml    ← CREAR
        └── dashboards/
            ├── dashboard.yml   ← CREAR (provider config)
            └── invernadero.json ← CREAR (dashboard JSON completo)

esp32_dht11_sensor/
└── esp32_dht11_sensor.ino      ← MODIFICAR: cambiar HTTP POST → MQTT publish

aws/
└── update_mqtt_infra.sh        ← CREAR (Elastic IP + SG ports + redeploy)
```

---

### TAREA M1 — Actualizar infraestructura AWS para MQTT

> **Prerequisito:** La infraestructura ya existe. Verificar antes de empezar:
> ```bash
> source aws/aws-resources.env
> aws ec2 describe-instances --instance-ids $EC2_1_ID --query 'Reservations[0].Instances[0].State.Name' --output text
> # Debe responder: running
> ```
> Si `aws-resources.env` no existe o está vacío, revisar con `aws ec2 describe-instances` para recuperar los IDs.

**Crear el archivo `aws/update_mqtt_infra.sh`** con el siguiente contenido exacto:

```bash
#!/bin/bash
set -e
source aws/aws-resources.env 2>/dev/null || { echo "ERROR: ejecuta primero deploy.sh"; exit 1; }

echo "=== Actualizando infraestructura AWS para MQTT stack ==="

# 1. Asignar Elastic IP a EC2-1 (el broker MQTT vive aquí)
echo "[1/4] Asignando Elastic IP..."
ALLOC_ID=$(aws ec2 allocate-address --domain vpc \
  --query 'AllocationId' --output text)
aws ec2 associate-address \
  --instance-id "$EC2_1_ID" \
  --allocation-id "$ALLOC_ID"
ELASTIC_IP=$(aws ec2 describe-addresses \
  --allocation-ids "$ALLOC_ID" \
  --query 'Addresses[0].PublicIp' --output text)
echo "ELASTIC_IP=$ELASTIC_IP" >> aws/aws-resources.env
echo "[1/4] ✅ Elastic IP: $ELASTIC_IP"

# 2. Abrir puertos en Security Group de EC2
echo "[2/4] Abriendo puertos MQTT/InfluxDB/Grafana en Security Group..."
for PORT in 1883 8086 3000; do
  aws ec2 authorize-security-group-ingress \
    --group-id "$EC2_SG_ID" \
    --protocol tcp \
    --port "$PORT" \
    --cidr 0.0.0.0/0 2>/dev/null \
    && echo "  Puerto $PORT abierto" \
    || echo "  Puerto $PORT ya existía"
done
echo "[2/4] ✅ Puertos abiertos"

# 3. Generar contraseña MQTT y archivo passwd de Mosquitto
echo "[3/4] Configurando credenciales MQTT..."
MQTT_USER="sensoruser"
MQTT_PASS="Sensor2024!"
# Usar docker para generar el hash (mosquitto_passwd)
# El archivo passwd se genera en el deploy con el hash correcto
echo "MQTT_USER=$MQTT_USER"  >> aws/aws-resources.env
echo "MQTT_PASS=$MQTT_PASS"  >> aws/aws-resources.env
echo "[3/4] ✅ Credenciales MQTT guardadas en aws-resources.env"

# 4. Mostrar resumen
echo ""
echo "=== RESUMEN ==="
echo "Elastic IP (broker MQTT): $ELASTIC_IP"
echo "Puerto MQTT: 1883"
echo "Puerto InfluxDB: 8086"
echo "Puerto Grafana: 3000"
echo ""
echo "Siguiente paso: TAREA M2 — actualizar docker-compose y redesplegar"
```

---

### TAREA M2 — Crear archivo mosquitto.conf

**Crear `app/mosquitto/mosquitto.conf`** con este contenido:

```
# Mosquitto broker — Invernadero IoT
listener 1883
allow_anonymous false
password_file /mosquitto/config/passwd

# Logging
log_dest stdout
log_type all

# Persistencia
persistence true
persistence_location /mosquitto/data/
```

**Crear `app/mosquitto/passwd`** — Este archivo contiene usuarios con contraseñas
hasheadas por mosquitto_passwd. Durante el primer arranque del contenedor se genera
con el siguiente comando (Claude Code debe ejecutarlo dentro del contenedor o usar
el approach de entrypoint):

El hash para `sensoruser:Sensor2024!` se genera así:
```bash
docker run --rm eclipse-mosquitto \
  mosquitto_passwd -b -c /tmp/passwd sensoruser Sensor2024! \
  && docker run --rm eclipse-mosquitto cat /tmp/passwd
```

**Alternativa simple:** crear el arquivo `app/mosquitto/passwd` vacío inicialmente
y generar el hash en el entrypoint del servicio mosquitto en docker-compose.

---

### TAREA M3 — Crear el servicio mqtt-bridge

**Crear `app/mqtt_bridge/requirements.txt`:**
```
paho-mqtt==1.6.1
influxdb-client==1.38.0
python-dotenv==1.0.0
```

**Crear `app/mqtt_bridge/Dockerfile`:**
```dockerfile
FROM python:3.11-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY bridge.py .
CMD ["python3", "-u", "bridge.py"]
```

**Crear `app/mqtt_bridge/bridge.py`** con este contenido completo:

```python
"""
mqtt_bridge.py — Suscribe al broker MQTT y escribe en InfluxDB 2.x

Variables de entorno requeridas:
  MQTT_BROKER   — hostname del broker (default: mosquitto)
  MQTT_PORT     — puerto (default: 1883)
  MQTT_USER     — usuario MQTT
  MQTT_PASS     — contraseña MQTT
  MQTT_TOPIC    — topic a suscribir (default: invernadero1/#)
  INFLUX_URL    — URL InfluxDB (default: http://influxdb:8086)
  INFLUX_TOKEN  — token de escritura de InfluxDB
  INFLUX_ORG    — organización InfluxDB (default: invernadero)
  INFLUX_BUCKET — bucket InfluxDB (default: sensores)
"""

import os, json, time, logging
from dotenv import load_dotenv
import paho.mqtt.client as mqtt
from influxdb_client import InfluxDBClient, Point, WritePrecision
from influxdb_client.client.write_api import SYNCHRONOUS

load_dotenv()
logging.basicConfig(level=logging.INFO,
    format="[%(asctime)s] %(levelname)s %(message)s",
    datefmt="%Y-%m-%dT%H:%M:%S")
log = logging.getLogger(__name__)

MQTT_BROKER  = os.getenv("MQTT_BROKER",  "mosquitto")
MQTT_PORT    = int(os.getenv("MQTT_PORT", "1883"))
MQTT_USER    = os.getenv("MQTT_USER",    "sensoruser")
MQTT_PASS    = os.getenv("MQTT_PASS",    "Sensor2024!")
MQTT_TOPIC   = os.getenv("MQTT_TOPIC",   "invernadero1/#")

INFLUX_URL    = os.getenv("INFLUX_URL",    "http://influxdb:8086")
INFLUX_TOKEN  = os.getenv("INFLUX_TOKEN",  "")
INFLUX_ORG    = os.getenv("INFLUX_ORG",    "invernadero")
INFLUX_BUCKET = os.getenv("INFLUX_BUCKET", "sensores")

write_api = None

def get_influx_write_api():
    global write_api
    if write_api is None:
        client = InfluxDBClient(url=INFLUX_URL, token=INFLUX_TOKEN, org=INFLUX_ORG)
        write_api = client.write_api(write_options=SYNCHRONOUS)
    return write_api

def on_connect(client, userdata, flags, rc):
    if rc == 0:
        log.info(f"Conectado al broker MQTT {MQTT_BROKER}:{MQTT_PORT}")
        client.subscribe(MQTT_TOPIC)
        log.info(f"Suscrito a topic: {MQTT_TOPIC}")
    else:
        log.error(f"Error de conexión MQTT, código: {rc}")

def on_message(client, userdata, msg):
    topic = msg.topic
    payload = msg.payload.decode("utf-8").strip()
    log.info(f"Mensaje recibido | topic={topic} | payload={payload}")

    try:
        value = float(payload)
    except ValueError:
        try:
            data = json.loads(payload)
            value = float(data.get("value", data.get("temperatura",
                          data.get("temperature", data.get("humedad",
                          data.get("humidity", 0))))))
        except Exception as e:
            log.warning(f"No se pudo parsear el payload: {e}")
            return

    # Determinar el campo según el topic
    parts = topic.split("/")
    measurement_type = parts[-1] if len(parts) > 1 else "unknown"
    device_id = parts[0] if len(parts) > 0 else "esp32"

    field_name = "temperature" if "temperatura" in measurement_type else \
                 "humidity"    if "humedad"     in measurement_type else \
                 measurement_type

    try:
        api = get_influx_write_api()
        point = (
            Point("sensor_data")
            .tag("device",   device_id)
            .tag("topic",    topic)
            .field(field_name, value)
        )
        api.write(bucket=INFLUX_BUCKET, org=INFLUX_ORG, record=point)
        log.info(f"✅ Escrito en InfluxDB: {field_name}={value} device={device_id}")
    except Exception as e:
        log.error(f"Error escribiendo en InfluxDB: {e}")

def main():
    log.info("=== mqtt-bridge iniciando ===")
    log.info(f"Broker: {MQTT_BROKER}:{MQTT_PORT} | Topic: {MQTT_TOPIC}")
    log.info(f"InfluxDB: {INFLUX_URL} | Bucket: {INFLUX_BUCKET}")

    # Esperar a que InfluxDB y Mosquitto estén listos
    time.sleep(10)

    client = mqtt.Client(client_id="mqtt-bridge-influx")
    client.username_pw_set(MQTT_USER, MQTT_PASS)
    client.on_connect = on_connect
    client.on_message = on_message

    while True:
        try:
            client.connect(MQTT_BROKER, MQTT_PORT, keepalive=60)
            client.loop_forever()
        except Exception as e:
            log.error(f"Error de conexión, reintentando en 5s: {e}")
            time.sleep(5)

if __name__ == "__main__":
    main()
```

---

### TAREA M4 — Actualizar docker-compose.yml

**Modificar `app/docker-compose.yml`** para que quede exactamente así:

```yaml
services:

  # ─── Broker MQTT ─────────────────────────────────────────────────────────────
  mosquitto:
    image: eclipse-mosquitto:2.0
    container_name: mosquitto
    ports:
      - "1883:1883"
    volumes:
      - ./mosquitto/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro
      - mosquitto_passwd:/mosquitto/config
      - mosquitto_data:/mosquitto/data
      - mosquitto_logs:/mosquitto/log
    entrypoint: >
      sh -c "
        mosquitto_passwd -b -c /mosquitto/config/passwd ${MQTT_USER:-sensoruser} ${MQTT_PASS:-Sensor2024!} &&
        exec mosquitto -c /mosquitto/config/mosquitto.conf
      "
    restart: unless-stopped
    healthcheck:
      test: ["CMD-SHELL", "mosquitto_pub -h localhost -p 1883 -u ${MQTT_USER:-sensoruser} -P ${MQTT_PASS:-Sensor2024!} -t test/health -m ping -q 0 || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 15s

  # ─── Time-series DB ───────────────────────────────────────────────────────────
  influxdb:
    image: influxdb:2.7
    container_name: influxdb
    ports:
      - "8086:8086"
    environment:
      - DOCKER_INFLUXDB_INIT_MODE=setup
      - DOCKER_INFLUXDB_INIT_USERNAME=${INFLUX_ADMIN_USER:-admin}
      - DOCKER_INFLUXDB_INIT_PASSWORD=${INFLUX_ADMIN_PASS:-Influx2024!}
      - DOCKER_INFLUXDB_INIT_ORG=${INFLUX_ORG:-invernadero}
      - DOCKER_INFLUXDB_INIT_BUCKET=${INFLUX_BUCKET:-sensores}
      - DOCKER_INFLUXDB_INIT_ADMIN_TOKEN=${INFLUX_TOKEN:-invernadero-super-secret-token}
    volumes:
      - influxdb_data:/var/lib/influxdb2
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:8086/health"]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 30s

  # ─── MQTT → InfluxDB bridge ───────────────────────────────────────────────────
  mqtt-bridge:
    build: ./mqtt_bridge
    container_name: mqtt-bridge
    env_file:
      - .env
    environment:
      - MQTT_BROKER=mosquitto
      - INFLUX_URL=http://influxdb:8086
    depends_on:
      mosquitto:
        condition: service_healthy
      influxdb:
        condition: service_healthy
    restart: unless-stopped

  # ─── Visualización ────────────────────────────────────────────────────────────
  grafana:
    image: grafana/grafana:10.2.0
    container_name: grafana
    ports:
      - "3000:3000"
    environment:
      - GF_SECURITY_ADMIN_USER=${GRAFANA_ADMIN_USER:-admin}
      - GF_SECURITY_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASS:-Grafana2024!}
      - GF_INSTALL_PLUGINS=grafana-clock-panel
    volumes:
      - grafana_data:/var/lib/grafana
      - ./grafana/provisioning:/etc/grafana/provisioning:ro
    depends_on:
      influxdb:
        condition: service_healthy
    restart: unless-stopped
    healthcheck:
      test: ["CMD-SHELL", "curl -f http://localhost:3000/api/health || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 30s

  # ─── Flask API (existente) ────────────────────────────────────────────────────
  web:
    build: .
    container_name: sensordash
    ports:
      - "5000:5000"
    env_file:
      - .env
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:5000/api/status"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 30s

volumes:
  mosquitto_passwd:
  mosquitto_data:
  mosquitto_logs:
  influxdb_data:
  grafana_data:
```

---

### TAREA M5 — Actualizar .env

**Agregar al archivo `app/.env`** las siguientes variables nuevas
(sin borrar las existentes):

```env
# ─── MQTT (Mosquitto broker) ──────────────────────────────────────────────────
MQTT_USER=sensoruser
MQTT_PASS=Sensor2024!
MQTT_BROKER=mosquitto
MQTT_PORT=1883
MQTT_TOPIC=invernadero1/#

# ─── InfluxDB 2.x ─────────────────────────────────────────────────────────────
INFLUX_ADMIN_USER=admin
INFLUX_ADMIN_PASS=Influx2024!
INFLUX_ORG=invernadero
INFLUX_BUCKET=sensores
INFLUX_TOKEN=invernadero-super-secret-token
INFLUX_URL=http://influxdb:8086

# ─── Grafana ──────────────────────────────────────────────────────────────────
GRAFANA_ADMIN_USER=admin
GRAFANA_ADMIN_PASS=Grafana2024!
```

---

### TAREA M6 — Crear provisioning de Grafana

**Crear `app/grafana/provisioning/datasources/influxdb.yml`:**

```yaml
apiVersion: 1

datasources:
  - name: InfluxDB
    type: influxdb
    access: proxy
    url: http://influxdb:8086
    jsonData:
      version: Flux
      organization: invernadero
      defaultBucket: sensores
      tlsSkipVerify: true
    secureJsonData:
      token: invernadero-super-secret-token
    isDefault: true
    editable: false
```

**Crear `app/grafana/provisioning/dashboards/dashboard.yml`:**

```yaml
apiVersion: 1

providers:
  - name: invernadero
    orgId: 1
    folder: Invernadero
    type: file
    disableDeletion: false
    editable: true
    options:
      path: /etc/grafana/provisioning/dashboards
```

**Crear `app/grafana/provisioning/dashboards/invernadero.json`:**

Este es un dashboard JSON completo de Grafana. Debe contener:
- Panel "Temperatura actual" — stat panel mostrando el último valor de temperature
- Panel "Humedad actual" — stat panel mostrando el último valor de humidity
- Panel "Temperatura histórica" — time series graph de temperature en las últimas 6h
- Panel "Humedad histórica" — time series graph de humidity en las últimas 6h
- Alertas:
  - Temperatura > 35°C → notification channel "default"
  - Humedad < 30% → notification channel "default"

Usar queries Flux para InfluxDB:
```
// Temperatura última hora
from(bucket: "sensores")
  |> range(start: -6h)
  |> filter(fn: (r) => r._measurement == "sensor_data")
  |> filter(fn: (r) => r._field == "temperature")
  |> aggregateWindow(every: 1m, fn: mean, createEmpty: false)
  |> yield(name: "mean")

// Humedad última hora
from(bucket: "sensores")
  |> range(start: -6h)
  |> filter(fn: (r) => r._measurement == "sensor_data")
  |> filter(fn: (r) => r._field == "humidity")
  |> aggregateWindow(every: 1m, fn: mean, createEmpty: false)
  |> yield(name: "mean")
```

Generar el JSON completo del dashboard usando la API JSON de Grafana.
El `uid` del dashboard puede ser `invernadero-01`.

---

### TAREA M7 — Modificar ESP32 para MQTT

**Modificar `esp32_dht11_sensor/esp32_dht11_sensor.ino`** para usar MQTT
en lugar de HTTP POST. Mantener la misma estructura y comentarios del archivo original.

Cambios requeridos:

1. **Librerías a agregar** (instalar desde Library Manager):
   - `PubSubClient` (by Nick O'Leary) — cliente MQTT para ESP32

2. **Variables de configuración nuevas:**
   ```cpp
   // ─── Configuración MQTT ──────────────────────────────────────────────────────
   const char* MQTT_BROKER   = "<ELASTIC_IP>";  // ← Reemplazar con IP real de aws-resources.env
   const int   MQTT_PORT     = 1883;
   const char* MQTT_USER     = "sensoruser";
   const char* MQTT_PASSWORD = "Sensor2024!";
   const char* MQTT_CLIENT_ID = "ESP32-invernadero-01";

   // Topics MQTT
   const char* TOPIC_TEMPERATURA = "invernadero1/temperatura";
   const char* TOPIC_HUMEDAD     = "invernadero1/humedad";
   const char* TOPIC_STATUS      = "invernadero1/status";
   ```

3. **Incluir PubSubClient:**
   ```cpp
   #include <PubSubClient.h>
   ```

4. **Declarar clientes:**
   ```cpp
   WiFiClient   espClient;
   PubSubClient mqttClient(espClient);
   ```

5. **Función `conectarMQTT()`:**
   ```cpp
   void conectarMQTT() {
     mqttClient.setServer(MQTT_BROKER, MQTT_PORT);
     int intentos = 0;
     while (!mqttClient.connected() && intentos < 5) {
       Serial.printf("[MQTT] Conectando a %s...\n", MQTT_BROKER);
       if (mqttClient.connect(MQTT_CLIENT_ID, MQTT_USER, MQTT_PASSWORD)) {
         Serial.println("[MQTT] ✅ Conectado!");
         mqttClient.publish(TOPIC_STATUS, "online");
       } else {
         Serial.printf("[MQTT] ✗ Error %d, reintentando...\n", mqttClient.state());
         delay(2000);
         intentos++;
       }
     }
   }
   ```

6. **Función `publicarDatos(float temperatura, float humedad)`:**
   ```cpp
   void publicarDatos(float temperatura, float humedad) {
     if (!mqttClient.connected()) conectarMQTT();
     if (!mqttClient.connected()) {
       Serial.println("[MQTT] Sin conexión, no se puede publicar.");
       return;
     }

     char bufTemp[10], bufHum[10];
     dtostrf(temperatura, 4, 1, bufTemp);
     dtostrf(humedad,     4, 1, bufHum);

     bool okTemp = mqttClient.publish(TOPIC_TEMPERATURA, bufTemp, true);
     bool okHum  = mqttClient.publish(TOPIC_HUMEDAD,     bufHum,  true);

     Serial.printf("[MQTT] %s → %s | %s → %s\n",
       TOPIC_TEMPERATURA, bufTemp, TOPIC_HUMEDAD, bufHum);
     Serial.printf("[MQTT] Resultado: temp=%s hum=%s\n",
       okTemp ? "OK" : "FAIL", okHum ? "OK" : "FAIL");
   }
   ```

7. **Actualizar `setup()`:** llamar `conectarMQTT()` después de `conectarWiFi()`

8. **Actualizar `loop()`:**
   - Reemplazar `enviarDatos(temperatura, humedad)` por `publicarDatos(temperatura, humedad)`
   - Agregar `mqttClient.loop()` al inicio del loop para mantener conexión viva

9. **Eliminar** los includes de `HTTPClient.h` y `ArduinoJson.h` (ya no se usan)

**Nota importante:** El ESP32 ahora solo necesita acceso al puerto 1883 de la Elastic IP.
No necesita acceso al ALB. El campo `SERVER_URL` ya no se usa.

---

### TAREA M8 — Redesplegar en AWS EC2

Una vez que todos los archivos anteriores estén creados, redesplegar en EC2:

```bash
# Cargar recursos AWS
source aws/aws-resources.env

# Subir nuevos archivos al EC2-1 (donde vive el broker MQTT)
# Crear estructura de directorios
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} '
  mkdir -p /home/ubuntu/app/mosquitto
  mkdir -p /home/ubuntu/app/mqtt_bridge
  mkdir -p /home/ubuntu/app/grafana/provisioning/datasources
  mkdir -p /home/ubuntu/app/grafana/provisioning/dashboards
'

# Copiar archivos actualizados
scp -i sensor-iot-key.pem \
  app/docker-compose.yml \
  app/.env \
  ubuntu@${EC2_1_IP}:/home/ubuntu/app/

scp -i sensor-iot-key.pem \
  app/mosquitto/mosquitto.conf \
  ubuntu@${EC2_1_IP}:/home/ubuntu/app/mosquitto/

scp -i sensor-iot-key.pem \
  app/mqtt_bridge/bridge.py \
  app/mqtt_bridge/requirements.txt \
  app/mqtt_bridge/Dockerfile \
  ubuntu@${EC2_1_IP}:/home/ubuntu/app/mqtt_bridge/

scp -i sensor-iot-key.pem \
  app/grafana/provisioning/datasources/influxdb.yml \
  ubuntu@${EC2_1_IP}:/home/ubuntu/app/grafana/provisioning/datasources/

scp -i sensor-iot-key.pem \
  app/grafana/provisioning/dashboards/dashboard.yml \
  app/grafana/provisioning/dashboards/invernadero.json \
  ubuntu@${EC2_1_IP}:/home/ubuntu/app/grafana/provisioning/dashboards/

# Redesplegar con docker compose
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} '
  cd /home/ubuntu/app
  docker compose down
  docker compose build mqtt-bridge
  docker compose up -d
  docker compose ps
'
```

---

### TAREA M9 — Verificar stack MQTT completo

```bash
source aws/aws-resources.env

echo "=== 1. Estado de contenedores ==="
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose ps'

echo ""
echo "=== 2. Logs de mosquitto ==="
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs mosquitto --tail=20'

echo ""
echo "=== 3. Test conexión MQTT (publicar mensaje de prueba) ==="
# Publicar desde EC2 al broker local
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'docker run --rm --network app_default eclipse-mosquitto:2.0 \
   mosquitto_pub -h mosquitto -p 1883 \
   -u sensoruser -P "Sensor2024!" \
   -t invernadero1/temperatura -m "28.5"'

echo ""
echo "=== 4. InfluxDB health ==="
curl -s http://${ELASTIC_IP}:8086/health | python3 -m json.tool

echo ""
echo "=== 5. Verificar dato en InfluxDB ==="
sleep 3  # esperar que el bridge procese el mensaje
curl -s "http://${ELASTIC_IP}:8086/api/v2/query?org=invernadero" \
  -H "Authorization: Token invernadero-super-secret-token" \
  -H "Content-Type: application/vnd.flux" \
  --data 'from(bucket:"sensores")
    |> range(start: -5m)
    |> filter(fn: (r) => r._measurement == "sensor_data")'

echo ""
echo "=== 6. Grafana health ==="
curl -s http://${ELASTIC_IP}:3000/api/health | python3 -m json.tool

echo ""
echo "=== URLs de acceso ==="
echo "Dashboard Flask:  http://${ALB_DNS}"
echo "Grafana:          http://${ELASTIC_IP}:3000  (admin/Grafana2024!)"
echo "InfluxDB UI:      http://${ELASTIC_IP}:8086  (admin/Influx2024!)"
echo "Broker MQTT:      ${ELASTIC_IP}:1883"
```

---

### TAREA M10 — Probar con ESP32 físico

1. Abrir `esp32_dht11_sensor/esp32_dht11_sensor.ino` en Arduino IDE
2. Instalar librería **PubSubClient** (by Nick O'Leary) desde Library Manager
3. Reemplazar `<ELASTIC_IP>` en `MQTT_BROKER` con el valor de `aws/aws-resources.env`
4. Compilar y cargar al ESP32
5. Abrir Serial Monitor a 115200 baud
6. Verificar mensajes:
   ```
   [WiFi] Conectado!
   [MQTT] ✅ Conectado!
   [Sensor] Temperatura: 25.4 °C | Humedad: 68.2 %
   [MQTT] invernadero1/temperatura → 25.4 | invernadero1/humedad → 68.2
   [MQTT] Resultado: temp=OK hum=OK
   ```
7. Verificar en Grafana (http://ELASTIC_IP:3000) que los datos aparecen en el dashboard

---

### Troubleshooting PARTE 3

#### Mosquitto no inicia
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs mosquitto'
# Verificar que el archivo passwd se generó correctamente
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'docker exec mosquitto cat /mosquitto/config/passwd'
```

#### mqtt-bridge no conecta a InfluxDB
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs mqtt-bridge'
# El bridge espera 10s al inicio — revisar si influxdb está healthy primero
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose ps influxdb'
```

#### ESP32 no conecta al broker MQTT
- Verificar que el puerto 1883 está abierto en el Security Group de AWS
- Verificar que `MQTT_BROKER` en el .ino tiene la Elastic IP correcta
- En Serial Monitor buscar el código de error de `mqttClient.state()`:
  - `-2` = servidor no alcanzable (firewall / IP incorrecta)
  - `-4` = timeout de conexión
  - `5`  = credenciales incorrectas

#### Grafana no muestra datos
- Verificar datasource: Grafana UI → Configuration → Data Sources → InfluxDB → Test
- El token debe coincidir con `INFLUX_TOKEN` en `.env` y en `influxdb.yml`
- Verificar que InfluxDB tiene datos: ir a InfluxDB UI → Data Explorer

#### Ver todos los logs a la vez
```bash
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs -f --tail=30'
```
