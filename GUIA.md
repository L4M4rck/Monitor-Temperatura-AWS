# Guía de uso — ESP32 + FastAPI + PostgreSQL + VirtualBox/Vagrant

## Estructura de archivos

```
proyecto/
├── Vagrantfile
├── provision.sh
├── GUIA.md
└── app/
    ├── main.py        ← FastAPI: endpoints, lógica de negocio
    ├── database.py    ← Conexión SQLAlchemy a PostgreSQL
    ├── models.py      ← Tabla sensor_readings
    ├── schemas.py     ← Validación Pydantic
    └── .env           ← Credenciales DB
esp32_dht11_sensor/
└── esp32_dht11_sensor.ino   ← Sketch Arduino para el ESP32
```

---

## Paso 1 — Levantar la VM

```bash
# Desde la carpeta raíz del proyecto (donde está el Vagrantfile)
vagrant up
```

Este comando:
- Descarga Ubuntu 22.04 (solo la primera vez, ~500 MB)
- Crea la VM en VirtualBox
- Ejecuta provision.sh automáticamente: instala Python, FastAPI, PostgreSQL y crea la DB

> Si ya tenías la VM creada y quieres re-ejecutar el provisioning:
> ```bash
> vagrant provision
> ```

---

## Paso 2 — Iniciar el servidor FastAPI

```bash
# Conectarse a la VM
vagrant ssh

# Dentro de la VM: iniciar el servicio
sudo systemctl start sensorapi
sudo systemctl status sensorapi   # verificar que esté corriendo

# O manualmente (útil para ver logs en tiempo real):
cd /home/vagrant/app
source venv/bin/activate
uvicorn main:app --host 0.0.0.0 --port 8000 --reload
```

---

## Paso 3 — Verificar la API

Desde tu navegador o desde la terminal del host:

```bash
# Documentación interactiva (Swagger UI)
http://localhost:8000/docs

# Verificar que corre
curl http://localhost:8000/

# Enviar una lectura de prueba manualmente
curl -X POST http://localhost:8000/sensor \
  -H "Content-Type: application/json" \
  -d '{"temperature": 24.5, "humidity": 65.0, "device_id": "TEST-01"}'

# Ver todas las lecturas
curl http://localhost:8000/sensor

# Ver solo la más reciente
curl http://localhost:8000/sensor/latest

# Descargar CSV
curl http://localhost:8000/sensor/export -o datos.csv
```

---

## Paso 4 — Configurar el ESP32 en Arduino IDE

### Librerías a instalar (Tools → Manage Libraries):
- `DHT sensor library` de Adafruit
- `Adafruit Unified Sensor`
- `ArduinoJson` de Benoit Blanchon

### Cambios obligatorios en el .ino:
```cpp
const char* WIFI_SSID     = "TU_SSID_WIFI";       // Tu red WiFi
const char* WIFI_PASSWORD = "TU_PASSWORD_WIFI";    // Tu contraseña WiFi
const char* SERVER_URL    = "http://192.168.56.10:8000/sensor"; // IP de la VM
```

> La IP `192.168.56.10` es la definida en el Vagrantfile para la red privada.
> El ESP32 debe estar en la **misma red local** que tu PC host.

### Conexión física DHT11 → ESP32:
| DHT11 Pin | ESP32 Pin |
|-----------|-----------|
| VCC       | 3.3V      |
| GND       | GND       |
| DATA      | GPIO 4    |

---

## Verificar datos en PostgreSQL (desde la VM)

```bash
vagrant ssh
sudo -u postgres psql -d sensordb

-- Ver todas las lecturas
SELECT * FROM sensor_readings ORDER BY timestamp DESC LIMIT 10;

-- Contar registros
SELECT COUNT(*) FROM sensor_readings;

-- Salir
\q
```

---

## Estructura de la tabla en PostgreSQL

```sql
CREATE TABLE sensor_readings (
    id          SERIAL PRIMARY KEY,
    timestamp   TIMESTAMP NOT NULL,
    temperature FLOAT NOT NULL,
    humidity    FLOAT NOT NULL,
    device_id   VARCHAR(50) NOT NULL
);
```

---

## Formato del CSV generado

```
id,timestamp,temperature,humidity,device_id
1,2026-05-01T10:30:00,25.4,68.2,ESP32-01
2,2026-05-01T10:30:10,25.3,68.5,ESP32-01
```

El archivo `sensor_data.csv` se crea en `/home/vagrant/app/` dentro de la VM.
Para descargarlo: `http://localhost:8000/sensor/export`

---

## Endpoints disponibles

| Método | Ruta              | Descripción                        |
|--------|-------------------|------------------------------------|
| GET    | /                 | Estado del servidor                |
| POST   | /sensor           | Recibir nueva lectura del ESP32    |
| GET    | /sensor           | Listar lecturas (param: limit, device_id) |
| GET    | /sensor/latest    | Última lectura                     |
| GET    | /sensor/export    | Descargar CSV                      |
| DELETE | /sensor           | Borrar todos los registros         |

---

## Próximo paso: Migración a AWS

Ver la segunda parte del proyecto — misma arquitectura pero:
- Servidor FastAPI en una **EC2 en subred pública**
- PostgreSQL en **RDS en subred privada**
- Security Groups para controlar el acceso
