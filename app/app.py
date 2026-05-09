"""
Sensor Dashboard — Flask + MySQL
Hace polling al ESP32-CAM (configurable por ENABLE_POLLING),
guarda en MySQL + CSV, y sirve el dashboard web.
"""

from flask import Flask, render_template, jsonify, request, send_file, abort
from sqlalchemy.orm import sessionmaker
from datetime import datetime, timedelta
from dotenv import load_dotenv
import threading
import requests
import csv
import io
import os

from database import engine, Base
from models import SensorReading

load_dotenv()

# ─── Configuración ────────────────────────────────────────────────────────────
ESP32_IP        = os.getenv("ESP32_IP",            "192.168.1.26")
ESP32_URL       = f"http://{ESP32_IP}/datos"
POLL_INTERVAL   = int(os.getenv("POLL_INTERVAL_SECONDS", "10"))
DEVICE_ID       = os.getenv("DEVICE_ID",           "ESP32-CAM-01")
LOCATION        = os.getenv("LOCATION",            "Invernadero - Planta Baja")
ENABLE_POLLING  = os.getenv("ENABLE_POLLING",      "true").lower() == "true"
CSV_FILE        = "sensor_data.csv"

Base.metadata.create_all(bind=engine)
Session = sessionmaker(bind=engine)

app = Flask(__name__)

esp32_status = {"online": False, "last_seen": None}


# ─── CSV ──────────────────────────────────────────────────────────────────────

def append_to_csv(reading):
    file_exists = os.path.isfile(CSV_FILE)
    with open(CSV_FILE, mode="a", newline="") as f:
        writer = csv.DictWriter(
            f, fieldnames=["id", "timestamp", "temperature", "humidity", "device_id"]
        )
        if not file_exists:
            writer.writeheader()
        writer.writerow({
            "id":          reading.id,
            "timestamp":   reading.timestamp.isoformat(),
            "temperature": reading.temperature,
            "humidity":    reading.humidity,
            "device_id":   reading.device_id,
        })


# ─── Polling ──────────────────────────────────────────────────────────────────

def poll_esp32():
    print(f"[Polling] Iniciando — {ESP32_URL} cada {POLL_INTERVAL}s")
    while True:
        try:
            resp = requests.get(ESP32_URL, timeout=5)
            resp.raise_for_status()
            data = resp.json()

            if not data.get("valido", False):
                print("[Polling] Lectura inválida, omitiendo.")
                esp32_status["online"] = False
            else:
                temp = round(float(data["temperatura"]), 1)
                hum  = round(float(data["humedad"]),     1)
                session = Session()
                try:
                    reading = SensorReading(
                        temperature=temp,
                        humidity=hum,
                        device_id=DEVICE_ID,
                        timestamp=datetime.utcnow()
                    )
                    session.add(reading)
                    session.commit()
                    session.refresh(reading)
                    append_to_csv(reading)
                    esp32_status["online"]    = True
                    esp32_status["last_seen"] = datetime.utcnow().isoformat()
                    print(f"[Polling] ✓ Temp: {temp}°C | Hum: {hum}%")
                finally:
                    session.close()

        except requests.exceptions.ConnectionError:
            print(f"[Polling] ✗ ESP32 no responde en {ESP32_URL}")
            esp32_status["online"] = False
        except Exception as e:
            print(f"[Polling] ✗ Error: {e}")
            esp32_status["online"] = False

        threading.Event().wait(POLL_INTERVAL)


# ─── Rutas Web ────────────────────────────────────────────────────────────────

@app.route("/")
def index():
    return render_template(
        "index.html",
        device_id=DEVICE_ID,
        location=LOCATION,
        esp32_ip=ESP32_IP,
        poll_interval=POLL_INTERVAL,
        polling_active=ENABLE_POLLING
    )


# ─── API ──────────────────────────────────────────────────────────────────────

@app.route("/api/status")
def api_status():
    session = Session()
    try:
        total = session.query(SensorReading).count()
        return jsonify({
            "server":          "ok",
            "device_id":       DEVICE_ID,
            "esp32_online":    esp32_status["online"],
            "esp32_last_seen": esp32_status["last_seen"],
            "esp32_url":       ESP32_URL,
            "polling_active":  ENABLE_POLLING,
            "total_readings":  total,
            "poll_interval":   POLL_INTERVAL
        })
    finally:
        session.close()


@app.route("/api/latest")
def api_latest():
    session = Session()
    try:
        reading = (
            session.query(SensorReading)
            .order_by(SensorReading.timestamp.desc())
            .first()
        )
        if not reading:
            return jsonify({"error": "Sin datos aún"}), 404
        age_seconds = (datetime.utcnow() - reading.timestamp).total_seconds()
        return jsonify({
            "temperature": reading.temperature,
            "humidity":    reading.humidity,
            "timestamp":   reading.timestamp.isoformat(),
            "device_id":   reading.device_id,
            "esp32_online": age_seconds < 60
        })
    finally:
        session.close()


@app.route("/api/historico")
def api_historico():
    horas   = int(request.args.get("horas", 1))
    desde   = datetime.utcnow() - timedelta(hours=horas)
    session = Session()
    try:
        readings = (
            session.query(SensorReading)
            .filter(SensorReading.timestamp >= desde)
            .order_by(SensorReading.timestamp.asc())
            .all()
        )
        return jsonify([{
            "timestamp":   r.timestamp.isoformat(),
            "temperature": r.temperature,
            "humidity":    r.humidity
        } for r in readings])
    finally:
        session.close()


@app.route("/api/estadisticas")
def api_estadisticas():
    horas   = int(request.args.get("horas", 1))
    desde   = datetime.utcnow() - timedelta(hours=horas)
    session = Session()
    try:
        readings = (
            session.query(SensorReading)
            .filter(SensorReading.timestamp >= desde)
            .all()
        )
        if not readings:
            return jsonify({
                "avg_temp": None, "avg_humidity": None,
                "max_temp": None, "min_temp": None,
                "max_humidity": None, "min_humidity": None,
                "count": 0
            })
        temps = [r.temperature for r in readings]
        hums  = [r.humidity    for r in readings]
        return jsonify({
            "avg_temp":     round(sum(temps) / len(temps), 1),
            "avg_humidity": round(sum(hums)  / len(hums),  1),
            "max_temp":     round(max(temps), 1),
            "min_temp":     round(min(temps), 1),
            "max_humidity": round(max(hums),  1),
            "min_humidity": round(min(hums),  1),
            "count":        len(readings)
        })
    finally:
        session.close()


@app.route("/api/registros")
def api_registros():
    """
    Registros paginados para la tabla del dashboard.
    Params: page (int, default 1), per_page (int, default 50, max 200)
    """
    page     = max(1, int(request.args.get("page",     1)))
    per_page = min(200, int(request.args.get("per_page", 50)))
    session  = Session()
    try:
        total = session.query(SensorReading).count()
        pages = max(1, -(-total // per_page))   # ceil division
        readings = (
            session.query(SensorReading)
            .order_by(SensorReading.timestamp.desc())
            .offset((page - 1) * per_page)
            .limit(per_page)
            .all()
        )
        return jsonify({
            "total":    total,
            "page":     page,
            "per_page": per_page,
            "pages":    pages,
            "data": [{
                "id":          r.id,
                "timestamp":   r.timestamp.isoformat(),
                "temperature": r.temperature,
                "humidity":    r.humidity,
                "device_id":   r.device_id
            } for r in readings]
        })
    finally:
        session.close()


@app.route("/sensor", methods=["POST"])
def sensor_push():
    """Recibe datos del ESP32 en modo PUSH."""
    data = request.get_json(silent=True)
    if not data:
        abort(400, description="JSON inválido o Content-Type incorrecto")

    try:
        temp = round(float(data["temperature"]), 1)
        hum  = round(float(data["humidity"]),    1)
    except (KeyError, ValueError, TypeError):
        abort(400, description="Se requieren 'temperature' y 'humidity' numéricos")

    device = data.get("device_id", DEVICE_ID)

    session = Session()
    try:
        reading = SensorReading(
            temperature=temp,
            humidity=hum,
            device_id=device,
            timestamp=datetime.utcnow()
        )
        session.add(reading)
        session.commit()
        session.refresh(reading)
        append_to_csv(reading)
        esp32_status["online"]    = True
        esp32_status["last_seen"] = datetime.utcnow().isoformat()
        print(f"[Push] ✓ device={device} temp={temp}°C hum={hum}%")
        return jsonify({
            "id":          reading.id,
            "temperature": reading.temperature,
            "humidity":    reading.humidity,
            "device_id":   reading.device_id,
            "timestamp":   reading.timestamp.isoformat()
        }), 201
    finally:
        session.close()


@app.route("/api/export")
def api_export():
    """Genera y descarga CSV en memoria con todos los registros."""
    session = Session()
    try:
        readings = (
            session.query(SensorReading)
            .order_by(SensorReading.timestamp.desc())
            .all()
        )
        output = io.StringIO()
        writer = csv.DictWriter(
            output,
            fieldnames=["id", "timestamp", "temperature", "humidity", "device_id"]
        )
        writer.writeheader()
        for r in readings:
            writer.writerow({
                "id":          r.id,
                "timestamp":   r.timestamp.isoformat(),
                "temperature": r.temperature,
                "humidity":    r.humidity,
                "device_id":   r.device_id
            })
        output.seek(0)
        return send_file(
            io.BytesIO(output.getvalue().encode("utf-8")),
            mimetype="text/csv",
            as_attachment=True,
            download_name=f"sensor_data_{datetime.utcnow().strftime('%Y%m%d_%H%M%S')}.csv"
        )
    finally:
        session.close()


# ─── Arranque ─────────────────────────────────────────────────────────────────

if __name__ == "__main__":
    if ENABLE_POLLING:
        t = threading.Thread(target=poll_esp32, daemon=True)
        t.start()
        print(f"[App] Polling activo → {ESP32_URL}")
    else:
        print("[App] Polling desactivado (modo solo lectura)")

    app.run(host="0.0.0.0", port=5000, debug=False)
