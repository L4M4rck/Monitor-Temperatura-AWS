# Monitor de Temperatura y Humedad — IoT con AWS

Dashboard web en tiempo real para monitoreo de temperatura y humedad en invernaderos, usando ESP32-CAM con DHT11, Flask, MySQL, HAProxy y stack MQTT+InfluxDB+Grafana.

---

## Arquitectura General

```
ESP32-CAM (DHT11)
    │
    ├── HTTP POST ──────────────────────────────────────────────────────────────┐
    │                                                                           ▼
    │                                                             Application Load Balancer (AWS)
    │                                                               ├── EC2-1 (Flask + Docker)
    │                                                               └── EC2-2 (Flask + Docker)
    │                                                                           │
    │                                                                    RDS MySQL 8.0
    │
    └── MQTT publish ───────────────────────────────────────────────────────────┐
         Topics: invernadero1/temperatura                                       ▼
                 invernadero1/humedad                               Mosquitto Broker (EC2-1)
                                                                               │
                                                                        mqtt-bridge (Python)
                                                                               │
                                                                       InfluxDB 2.x
                                                                               │
                                                                          Grafana
```

---

## Partes del Proyecto

### Parte 1 — Servidor Local (Vagrant + LXD)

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

**Componentes:**
- 4 VMs Ubuntu 22.04 gestionadas con Vagrant + VirtualBox
- LXD para contenedores internos en cada VM
- HAProxy con balanceo roundrobin y health checks
- Keepalived para VIP con failover automático
- Flask API + MySQL para almacenamiento de lecturas
- ESP32-CAM en `192.168.1.26` expone `GET /datos`

### Parte 2 — AWS (2 EC2 + ALB + RDS)

```
Internet → ALB (público, us-east-1)
    ├── EC2-1 (us-east-1a) → Docker: Flask app
    └── EC2-2 (us-east-1b) → Docker: Flask app
                │
         RDS MySQL 8.0 (subred privada)
```

**Componentes:**
- VPC 10.0.0.0/16 con subnets públicas y privadas
- 2 instancias EC2 Ubuntu 22.04 con Docker Compose
- RDS MySQL 8.0 en subred privada
- Application Load Balancer con health checks

### Parte 3 — Stack MQTT + InfluxDB + Grafana

```
ESP32 → Mosquitto Broker → mqtt-bridge → InfluxDB → Grafana
```

**Componentes:**
- **Mosquitto 2.0** — broker MQTT con autenticación
- **mqtt-bridge** — servicio Python que escribe en InfluxDB
- **InfluxDB 2.7** — base de datos de series temporales
- **Grafana 10.2** — dashboards y alertas en tiempo real

---

## Estructura de Archivos

```
├── Vagrantfile                          # Configura 4 VMs (lb1, lb2, vm-a, vm-b)
├── scripts/
│   ├── provision_lb.sh                  # HAProxy + Keepalived
│   ├── provision_vma.sh                 # VM-A: Flask + MySQL (LXD)
│   └── provision_vmb.sh                 # VM-B: Flask solo lectura (LXD)
├── app/
│   ├── app.py                           # Flask API principal
│   ├── database.py                      # Conexión SQLAlchemy
│   ├── models.py                        # Modelo SensorReading
│   ├── requirements.txt                 # Dependencias Python
│   ├── Dockerfile                       # Imagen Docker Flask
│   ├── docker-compose.yml               # Stack completo (Flask + MQTT + InfluxDB + Grafana)
│   ├── .env                             # Variables de entorno
│   ├── templates/
│   │   └── index.html                   # Dashboard web
│   ├── mosquitto/
│   │   └── mosquitto.conf               # Configuración broker MQTT
│   ├── mqtt_bridge/
│   │   ├── bridge.py                    # Puente MQTT → InfluxDB
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   └── grafana/
│       └── provisioning/
│           ├── datasources/
│           │   └── influxdb.yml         # Datasource InfluxDB
│           ├── dashboards/
│           │   ├── dashboard.yml        # Provider config
│           │   └── invernadero.json     # Dashboard JSON
│           └── alerting/
│               ├── rules.yml            # Reglas de alerta
│               ├── contactpoints.yml    # Canales de notificación
│               └── policies.yml        # Políticas de enrutamiento
├── aws/
│   ├── deploy.sh                        # Crea infraestructura AWS completa
│   ├── verify.sh                        # Verifica el despliegue
│   ├── migrate_db.sh                    # Migra datos locales a RDS
│   ├── update_mqtt_infra.sh             # Elastic IP + puertos MQTT
│   └── cleanup.sh                       # Destruye recursos AWS
└── esp32_dht11_sensor/
    └── esp32_dht11_sensor.ino           # Firmware ESP32-CAM (HTTP + MQTT)
```

---

## Hardware Requerido

| Componente     | Descripción                        |
|----------------|------------------------------------|
| ESP32-CAM      | Microcontrolador WiFi + cámara     |
| DHT11          | Sensor de temperatura y humedad    |
| Conexión DHT11 | VCC → 3.3V, GND → GND, DATA → GPIO 15 |

---

## API Flask — Endpoints

| Ruta                          | Método | Descripción                          |
|-------------------------------|--------|--------------------------------------|
| `/`                           | GET    | Dashboard web                        |
| `/api/status`                 | GET    | Estado del servidor y ESP32          |
| `/api/latest`                 | GET    | Última lectura registrada            |
| `/api/historico?horas=N`      | GET    | Historial (1, 6, 24, 168 horas)      |
| `/api/estadisticas?horas=N`   | GET    | Promedios, máximos y mínimos         |
| `/api/registros?page=N`       | GET    | Tabla paginada de registros          |
| `/api/export`                 | GET    | Descarga CSV con todos los registros |
| `/sensor`                     | POST   | Recibe datos del ESP32 (modo push)   |

---

## Topics MQTT

| Topic                       | Descripción              | Payload  |
|-----------------------------|--------------------------|----------|
| `invernadero1/temperatura`  | Temperatura en °C        | `"25.4"` |
| `invernadero1/humedad`      | Humedad relativa en %    | `"68.2"` |
| `invernadero1/status`       | Estado del dispositivo   | `"online"` |

---

## Variables de Entorno

| Variable           | VM-A (local) | VM-B (local)  | EC2-1 (AWS)    | EC2-2 (AWS)    |
|--------------------|--------------|---------------|----------------|----------------|
| `DB_HOST`          | bd-container | 192.168.56.20 | RDS endpoint   | RDS endpoint   |
| `ENABLE_POLLING`   | true         | false         | false          | false          |
| `DEVICE_ID`        | ESP32-CAM-VM-A | ESP32-CAM-VM-B | ESP32-EC2-1 | ESP32-EC2-2  |
| `MQTT_BROKER`      | —            | —             | mosquitto      | —              |
| `INFLUX_ORG`       | —            | —             | invernadero    | —              |
| `INFLUX_BUCKET`    | —            | —             | sensores       | —              |

---

## Despliegue Local (Vagrant)

### Prerequisitos
- Vagrant ≥ 2.4
- VirtualBox ≥ 6.1
- ESP32-CAM accesible en red local

```bash
# Verificar prerequisitos
vagrant --version && VBoxManage --version

# Levantar VMs (en orden)
vagrant up vm-a    # ~15 min (LXD descarga imagen Ubuntu)
vagrant up vm-b    # ~10 min
vagrant up lb1 lb2 # ~3 min

# Verificar
vagrant status
curl http://localhost:8080/api/status
curl http://localhost:8080/api/latest
```

**Accesos desde Windows host:**
- Dashboard: http://localhost:8080
- LB2 directo: http://localhost:8081
- HAProxy stats: http://localhost:8404

---

## Despliegue AWS

### Prerequisitos
- AWS CLI configurado (`aws configure`)
- Permisos IAM: EC2, RDS, S3, ELB, IAM

```bash
# Desplegar infraestructura (~20-25 min)
cd aws
chmod +x deploy.sh verify.sh migrate_db.sh cleanup.sh
bash deploy.sh

# Verificar (esperar 5 min después del deploy)
bash verify.sh

# Migrar datos locales a RDS
bash migrate_db.sh

# Ver dashboard
source aws-resources.env
echo "Dashboard: http://${ALB_DNS}"
```

### Prueba de Failover ALB
```bash
source aws/aws-resources.env

# Parar EC2-1 y verificar que ALB redirige a EC2-2
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose stop'
sleep 10
curl http://${ALB_DNS}/api/status

# Restaurar
ssh -i sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose start'
```

---

## Despliegue Stack MQTT (Parte 3)

```bash
# 1. Actualizar infraestructura AWS (Elastic IP + puertos)
source aws/aws-resources.env
bash aws/update_mqtt_infra.sh

# 2. Copiar archivos al EC2-1
scp -i aws/sensor-iot-key.pem -r app/ ubuntu@${EC2_1_IP}:/home/ubuntu/

# 3. Redesplegar con nuevo stack
ssh -i aws/sensor-iot-key.pem ubuntu@${EC2_1_IP} '
  cd /home/ubuntu/app
  docker compose down
  docker compose build mqtt-bridge
  docker compose up -d
  docker compose ps
'
```

**URLs de acceso:**
| Servicio      | URL                                  | Credenciales         |
|---------------|--------------------------------------|----------------------|
| Dashboard Flask | `http://<ALB_DNS>`                 | —                    |
| Grafana       | `http://<ELASTIC_IP>:3000`           | admin / Grafana2024! |
| InfluxDB UI   | `http://<ELASTIC_IP>:8086`           | admin / Influx2024!  |
| Broker MQTT   | `<ELASTIC_IP>:1883`                  | sensoruser / Sensor2024! |

---

## Firmware ESP32-CAM

### Librerías requeridas (Arduino Library Manager)
- `DHT sensor library` (Adafruit)
- `Adafruit Unified Sensor`
- `ArduinoJson` (Benoit Blanchon)
- `PubSubClient` (Nick O'Leary)

### Configuración
Editar las siguientes constantes en `esp32_dht11_sensor.ino`:

```cpp
const char* ssid       = "TU_WIFI";
const char* pass       = "TU_PASSWORD";
const char* SERVER_URL = "http://<ALB_DNS>/sensor";
const char* MQTT_BROKER = "<ELASTIC_IP>";
```

### Salida Serial Monitor (115200 baud)
```
=== ESP32-CAM + DHT11 (modo triple: web local + HTTP POST + MQTT) ===
[WiFi] Conectado! IP: 192.168.1.26
[MQTT] Conectado!
[DHT11] Temperatura: 25.4 C | Humedad: 68.2 %
[HTTP] POST http://<ALB>/sensor → 201
[MQTT] invernadero1/temperatura -> 25.4 | invernadero1/humedad -> 68.2
[MQTT] Resultado: temp=OK hum=OK
```

---

## Alertas Grafana

| Condición           | Umbral  | Canal        |
|---------------------|---------|--------------|
| Temperatura alta    | > 35 °C | Email / Slack |
| Humedad baja        | < 30 %  | Email / Slack |

---

## Troubleshooting

### Logs Docker en EC2
```bash
source aws/aws-resources.env
ssh -i aws/sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'cd /home/ubuntu/app && docker compose logs -f --tail=30'
```

### ESP32 no conecta al broker MQTT
- Código `-2`: IP incorrecta o firewall bloqueando puerto 1883
- Código `-4`: Timeout de conexión
- Código `5`: Credenciales incorrectas

### Mosquitto no inicia
```bash
ssh -i aws/sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  'docker exec mosquitto cat /mosquitto/config/passwd'
```

### Flask no conecta a RDS
```bash
source aws/aws-resources.env
ssh -i aws/sensor-iot-key.pem ubuntu@${EC2_1_IP} \
  "mysql -h ${RDS_ENDPOINT} -u sensoruser -psensorpass123 -e 'SHOW TABLES FROM sensordb;'"
```

---

## Tecnologías Utilizadas

| Capa           | Tecnología                              |
|----------------|-----------------------------------------|
| Hardware       | ESP32-CAM, DHT11                        |
| Firmware       | Arduino C++ (PubSubClient, ArduinoJson) |
| API Backend    | Python Flask + SQLAlchemy               |
| Base de datos  | MySQL 8.0 (local y RDS)                 |
| Time-series DB | InfluxDB 2.7                            |
| Mensajería     | Mosquitto MQTT 2.0                      |
| Visualización  | Grafana 10.2                            |
| Contenedores   | Docker Compose                          |
| Virtualización | Vagrant + VirtualBox + LXD              |
| Load Balancer  | HAProxy + Keepalived (local), ALB (AWS) |
| Cloud          | AWS EC2, RDS, ALB, VPC, S3, IAM         |
