/*
 * ESP32-CAM + DHT11
 * Modo triple:
 *   - Servidor web local en puerto 80: GET /       -> pagina HTML
 *                                      GET /datos  -> JSON {temperatura, humedad, valido}
 *   - HTTP POST al ALB (Flask) cada SEND_INTERVAL_MS -> Dashboard Flask/MySQL
 *   - MQTT publish al broker cada SEND_INTERVAL_MS  -> Grafana/InfluxDB
 *     Topic temperatura: invernadero1/temperatura
 *     Topic humedad:     invernadero1/humedad
 *
 * Librerias requeridas (instalar desde Library Manager en Arduino IDE):
 *   - DHT sensor library  (by Adafruit)
 *   - Adafruit Unified Sensor
 *   - ArduinoJson         (by Benoit Blanchon)
 *   - PubSubClient        (by Nick O'Leary)
 *
 * Conexion DHT11:
 *   VCC  -> 3.3V del ESP32-CAM
 *   GND  -> GND del ESP32-CAM
 *   DATA -> GPIO 15
 */

#include <WiFi.h>
#include <WebServer.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <PubSubClient.h>
#include "DHT.h"

// --- WiFi --------------------------------------------------------------------
const char* ssid = "FAMILIA_ACOSTA_OSORIO";
const char* pass = "Edgar1983";

// --- Servidor AWS (ALB) ------------------------------------------------------
const char* SERVER_URL = "http://sensor-iot-alb-1251625030.us-east-1.elb.amazonaws.com/sensor";
const char* DEVICE_ID  = "ESP32-CAM-01";

// --- Configuracion MQTT ------------------------------------------------------
const char* MQTT_BROKER    = "3.224.150.181";  // Elastic IP EC2-1 (aws-resources.env)
const int   MQTT_PORT      = 1883;
const char* MQTT_USER      = "sensoruser";
const char* MQTT_PASSWORD  = "Sensor2024!";
const char* MQTT_CLIENT_ID = "ESP32-invernadero-01";

// Topics MQTT
const char* TOPIC_TEMPERATURA = "invernadero1/temperatura";
const char* TOPIC_HUMEDAD     = "invernadero1/humedad";
const char* TOPIC_STATUS      = "invernadero1/status";

// --- DHT11 -------------------------------------------------------------------
#define DHTPIN  15
#define DHTTYPE DHT11
DHT dht(DHTPIN, DHTTYPE);

// --- Servidor web local ------------------------------------------------------
WebServer server(80);

// --- Clientes ----------------------------------------------------------------
WiFiClient   espClient;
PubSubClient mqttClient(espClient);

// --- Variables de lectura ----------------------------------------------------
float temperatura  = 0;
float humedad      = 0;
bool  lecturaValida = false;

// --- Temporizadores ----------------------------------------------------------
const unsigned long INTERVALO_LECTURA_MS = 2000;   // DHT11 necesita ~2 s
const unsigned long SEND_INTERVAL_MS     = 10000;  // enviar cada 10 s

unsigned long ultimaLectura = 0;
unsigned long ultimoEnvio   = 0;


// --- Leer DHT11 --------------------------------------------------------------
void leerDHT() {
  if (millis() - ultimaLectura < INTERVALO_LECTURA_MS) return;
  ultimaLectura = millis();

  float h = dht.readHumidity();
  float t = dht.readTemperature();

  if (isnan(h) || isnan(t)) {
    Serial.println("[DHT11] Error: lectura invalida. Revisa cableado o pin.");
    lecturaValida = false;
    return;
  }

  humedad     = h;
  temperatura = t;
  lecturaValida = true;

  Serial.printf("[DHT11] Temperatura: %.1f C | Humedad: %.1f %%\n", temperatura, humedad);
}


// --- Enviar datos a AWS (HTTP POST) ------------------------------------------
void enviarDatos() {
  if (!lecturaValida) {
    Serial.println("[HTTP] Sin lectura valida, no se envia.");
    return;
  }
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("[HTTP] Sin WiFi, no se puede enviar.");
    return;
  }

  HTTPClient http;
  http.begin(SERVER_URL);
  http.addHeader("Content-Type", "application/json");

  JsonDocument doc;
  doc["temperature"] = round(temperatura * 10) / 10.0;
  doc["humidity"]    = round(humedad     * 10) / 10.0;
  doc["device_id"]   = DEVICE_ID;

  String body;
  serializeJson(doc, body);

  Serial.printf("[HTTP] POST %s\n", SERVER_URL);
  Serial.printf("[HTTP] Body: %s\n", body.c_str());

  int httpCode = http.POST(body);

  if (httpCode > 0) {
    Serial.printf("[HTTP] Respuesta: %d\n", httpCode);
    if (httpCode == 201) {
      Serial.println("[HTTP] Guardado en AWS: " + http.getString());
    } else {
      Serial.println("[HTTP] Respuesta inesperada del servidor.");
    }
  } else {
    Serial.printf("[HTTP] Error de conexion: %s\n", http.errorToString(httpCode).c_str());
  }

  http.end();
}


// --- Conectar a broker MQTT --------------------------------------------------
void conectarMQTT() {
  mqttClient.setServer(MQTT_BROKER, MQTT_PORT);
  int intentos = 0;
  while (!mqttClient.connected() && intentos < 5) {
    Serial.printf("[MQTT] Conectando a %s...\n", MQTT_BROKER);
    if (mqttClient.connect(MQTT_CLIENT_ID, MQTT_USER, MQTT_PASSWORD)) {
      Serial.println("[MQTT] Conectado!");
      mqttClient.publish(TOPIC_STATUS, "online");
    } else {
      Serial.printf("[MQTT] Error %d, reintentando...\n", mqttClient.state());
      delay(2000);
      intentos++;
    }
  }
}


// --- Publicar datos via MQTT -------------------------------------------------
void publicarDatos() {
  if (!lecturaValida) return;

  if (!mqttClient.connected()) conectarMQTT();
  if (!mqttClient.connected()) {
    Serial.println("[MQTT] Sin conexion, no se puede publicar.");
    return;
  }

  char bufTemp[10], bufHum[10];
  dtostrf(temperatura, 4, 1, bufTemp);
  dtostrf(humedad,     4, 1, bufHum);

  bool okTemp = mqttClient.publish(TOPIC_TEMPERATURA, bufTemp, true);
  bool okHum  = mqttClient.publish(TOPIC_HUMEDAD,     bufHum,  true);

  Serial.printf("[MQTT] %s -> %s | %s -> %s\n",
    TOPIC_TEMPERATURA, bufTemp, TOPIC_HUMEDAD, bufHum);
  Serial.printf("[MQTT] Resultado: temp=%s hum=%s\n",
    okTemp ? "OK" : "FAIL", okHum ? "OK" : "FAIL");
}


// --- Handlers servidor web local ---------------------------------------------
void paginaPrincipal() {
  String html = "<!DOCTYPE html><html>";
  html += "<head>";
  html += "<meta charset='UTF-8'>";
  html += "<meta name='viewport' content='width=device-width, initial-scale=1.0'>";
  html += "<meta http-equiv='refresh' content='3'>";
  html += "<title>ESP32-CAM DHT11</title>";
  html += "<style>";
  html += "body{font-family:Arial;text-align:center;background:#111;color:white;padding-top:40px;}";
  html += ".card{background:#222;padding:25px;border-radius:15px;display:inline-block;box-shadow:0 0 15px #000;}";
  html += "h1{color:#00ff99;}";
  html += ".dato{font-size:32px;margin:15px;}";
  html += "</style>";
  html += "</head>";
  html += "<body>";
  html += "<div class='card'>";
  html += "<h1>ESP32-CAM + DHT11</h1>";

  if (lecturaValida) {
    html += "<div class='dato'>Temperatura: " + String(temperatura) + " C</div>";
    html += "<div class='dato'>Humedad: "     + String(humedad)     + " %</div>";
  } else {
    html += "<div class='dato'>Esperando lectura valida...</div>";
  }

  html += "<p>La pagina se actualiza cada 3 segundos.</p>";
  html += "<p>JSON: <a style='color:#00ff99;' href='/datos'>/datos</a></p>";
  html += "</div>";
  html += "</body></html>";

  server.send(200, "text/html", html);
}

void datosJSON() {
  String json = "{";
  json += "\"temperatura\":"  + String(temperatura) + ",";
  json += "\"humedad\":"      + String(humedad)     + ",";
  json += "\"valido\":";
  json += lecturaValida ? "true" : "false";
  json += "}";
  server.send(200, "application/json", json);
}


// --- WiFi --------------------------------------------------------------------
void conectarWiFi() {
  Serial.printf("[WiFi] Conectando a %s", ssid);
  WiFi.mode(WIFI_STA);
  WiFi.begin(ssid, pass);

  int intentos = 0;
  while (WiFi.status() != WL_CONNECTED && intentos < 30) {
    delay(500);
    Serial.print(".");
    intentos++;
  }
  Serial.println();

  if (WiFi.status() == WL_CONNECTED) {
    Serial.println("[WiFi] Conectado!");
    Serial.print("[WiFi] IP: ");
    Serial.println(WiFi.localIP());
  } else {
    Serial.println("[WiFi] No se pudo conectar. Reintentara en el proximo ciclo.");
  }
}


// --- Setup -------------------------------------------------------------------
void setup() {
  Serial.begin(115200);
  delay(1000);
  Serial.println("\n=== ESP32-CAM + DHT11 (modo triple: web local + HTTP POST + MQTT) ===");

  dht.begin();
  delay(2000);  // estabilizar DHT11

  conectarWiFi();
  conectarMQTT();

  server.on("/",      paginaPrincipal);
  server.on("/datos", datosJSON);
  server.begin();
  Serial.println("[Web] Servidor local iniciado en puerto 80.");
  Serial.printf("[AWS] Enviando a: %s cada %lu s\n", SERVER_URL, SEND_INTERVAL_MS / 1000);
  Serial.printf("[MQTT] Broker: %s:%d | Publicando cada %lu s\n",
    MQTT_BROKER, MQTT_PORT, SEND_INTERVAL_MS / 1000);
}


// --- Loop --------------------------------------------------------------------
void loop() {
  mqttClient.loop();  // mantener conexion MQTT viva

  // Reconexion automatica WiFi
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("[WiFi] Desconectado. Reconectando...");
    conectarWiFi();
  }

  leerDHT();             // actualiza temperatura/humedad cada 2 s
  server.handleClient(); // atiende peticiones HTTP locales

  // Enviar a Flask (HTTP) y MQTT cada SEND_INTERVAL_MS
  if (millis() - ultimoEnvio >= SEND_INTERVAL_MS) {
    ultimoEnvio = millis();
    enviarDatos();    // -> Flask/MySQL (ALB)
    publicarDatos();  // -> Grafana/InfluxDB (MQTT)
  }
}
