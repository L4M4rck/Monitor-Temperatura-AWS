"""
mqtt_bridge.py -- Suscribe al broker MQTT y escribe en InfluxDB 2.x

Variables de entorno requeridas:
  MQTT_BROKER   -- hostname del broker (default: mosquitto)
  MQTT_PORT     -- puerto (default: 1883)
  MQTT_USER     -- usuario MQTT
  MQTT_PASS     -- contrasena MQTT
  MQTT_TOPIC    -- topic a suscribir (default: invernadero1/#)
  INFLUX_URL    -- URL InfluxDB (default: http://influxdb:8086)
  INFLUX_TOKEN  -- token de escritura de InfluxDB
  INFLUX_ORG    -- organizacion InfluxDB (default: invernadero)
  INFLUX_BUCKET -- bucket InfluxDB (default: sensores)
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
        log.error(f"Error de conexion MQTT, codigo: {rc}")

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

    # Determinar el campo segun el topic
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
        log.info(f"Escrito en InfluxDB: {field_name}={value} device={device_id}")
    except Exception as e:
        log.error(f"Error escribiendo en InfluxDB: {e}")

def main():
    log.info("=== mqtt-bridge iniciando ===")
    log.info(f"Broker: {MQTT_BROKER}:{MQTT_PORT} | Topic: {MQTT_TOPIC}")
    log.info(f"InfluxDB: {INFLUX_URL} | Bucket: {INFLUX_BUCKET}")

    # Esperar a que InfluxDB y Mosquitto esten listos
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
            log.error(f"Error de conexion, reintentando en 5s: {e}")
            time.sleep(5)

if __name__ == "__main__":
    main()
