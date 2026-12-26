/*
 * OpenPisoWiFi ESP8266 / NodeMCU Coinbox Controller (v1.1.0)
 *
 * Features:
 * - Auto-discovers open "OpenPisoWiFi-*" SSIDs or uses EEPROM-saved SSID/secret
 * - USB Serial configurator (115200 baud): SET_SSID, SET_PASS, SET_SECRET, GET_INFO, REBOOT
 * - Controls coin-acceptor power via relay (OFF at boot, ON only when slot is open)
 * - Interrupt-driven falling-edge coin pulse counter with electrical-noise rejection
 * - Polls /api/coin-slot/state, posts /api/coin-payment and /api/heartbeat
 * - Automatic Wi-Fi HTTP OTA update from http://10.0.0.1:9000/api/ota when ota_id changes
 * - 3-minute HTTP watchdog auto-reboot
 */

#include <Arduino.h>
#include <EEPROM.h>
#include <ESP8266WiFi.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266httpUpdate.h>
#include <WiFiClient.h>

// --- Defaults ---
static const char* ROUTER_HOST        = "10.0.0.1";
static const uint16_t ROUTER_PORT     = 9000;
static const char* DEFAULT_SECRET     = "openwifi-local-key";
static const char* FW_VERSION         = "1.1.0";
static const char* AUTO_SSID_PREFIX   = "OpenPisoWiFi-";

// --- GPIO Pinout (NodeMCU v2 / ESP-12E) ---
static const uint8_t PIN_COIN_PULSE   = D5; // GPIO14 (INPUT_PULLUP, falling edge from coin acceptor)
static const uint8_t PIN_COIN_RELAY   = D6; // GPIO12 (Relay / MOSFET controlling 12V coin slot power)
static const bool RELAY_ACTIVE_HIGH   = true;

// --- Pulse timing thresholds (milliseconds) ---
static const unsigned long MIN_PULSE_GAP_MS  = 25;   // Reject spikes faster than 25ms (EMI/noise)
static const unsigned long COIN_BURST_END_MS = 250;  // Commit pulse burst after 250ms idle

// --- Intervals ---
static const unsigned long POLL_INTERVAL_MS      = 500;
static const unsigned long HEARTBEAT_INTERVAL_MS = 30000;
static const unsigned long WIFI_RETRY_MS         = 15000;
static const unsigned long WATCHDOG_TIMEOUT_MS   = 180000; // 3 minutes without HTTP success

// --- Persistent EEPROM Config ---
struct CoinboxConfig {
  char magic[4];       // "OPW1"
  char ssid[33];       // Empty = auto-discover strongest open OpenPisoWiFi-*
  char pass[65];       // Empty = open Wi-Fi
  char secret[48];     // X-Coinbox-Key header
  char lastOtaId[20];  // Last applied OTA ID to avoid re-flashing same image
};

static CoinboxConfig g_cfg;
static String g_activeSsid;
static String g_serialLine;

volatile uint32_t g_pulseCount   = 0;
volatile uint32_t g_lastPulseMs  = 0;
volatile bool     g_burstInvalid = false;

bool g_slotOpen = false;
unsigned long g_lastPollMs      = 0;
unsigned long g_lastHeartbeatMs = 0;
unsigned long g_lastHttpOkMs    = 0;
unsigned long g_lastWifiTryMs   = 0;
String g_deviceId;

void setRelay(bool on) {
  digitalWrite(PIN_COIN_RELAY, (on == RELAY_ACTIVE_HIGH) ? HIGH : LOW);
  g_slotOpen = on;
}

void saveConfig() {
  memcpy(g_cfg.magic, "OPW1", 4);
  EEPROM.put(0, g_cfg);
  EEPROM.commit();
}

void loadConfig() {
  EEPROM.begin(sizeof(CoinboxConfig) + 16);
  EEPROM.get(0, g_cfg);
  if (memcmp(g_cfg.magic, "OPW1", 4) != 0) {
    memset(&g_cfg, 0, sizeof(g_cfg));
    memcpy(g_cfg.magic, "OPW1", 4);
    strncpy(g_cfg.secret, DEFAULT_SECRET, sizeof(g_cfg.secret) - 1);
    saveConfig();
  }
  g_cfg.ssid[sizeof(g_cfg.ssid) - 1] = '\0';
  g_cfg.pass[sizeof(g_cfg.pass) - 1] = '\0';
  g_cfg.secret[sizeof(g_cfg.secret) - 1] = '\0';
  g_cfg.lastOtaId[sizeof(g_cfg.lastOtaId) - 1] = '\0';
  if (g_cfg.secret[0] == '\0') {
    strncpy(g_cfg.secret, DEFAULT_SECRET, sizeof(g_cfg.secret) - 1);
  }
}

void IRAM_ATTR onCoinPulse() {
  if (!g_slotOpen) return;
  uint32_t now = millis();
  uint32_t gap = now - g_lastPulseMs;
  if (g_pulseCount > 0 && gap < MIN_PULSE_GAP_MS) {
    g_burstInvalid = true;
    return;
  }
  g_pulseCount++;
  g_lastPulseMs = now;
}

String discoverOpenPisoWifi() {
  Serial.println("[wifi] scanning for OpenPisoWiFi-*...");
  int n = WiFi.scanNetworks(false, false);
  String bestSsid = "";
  int32_t bestRssi = -1000;
  for (int i = 0; i < n; i++) {
    String s = WiFi.SSID(i);
    int32_t rssi = WiFi.RSSI(i);
    if (s.startsWith(AUTO_SSID_PREFIX) && WiFi.encryptionType(i) == ENC_TYPE_NONE) {
      if (rssi > bestRssi) {
        bestRssi = rssi;
        bestSsid = s;
      }
    }
  }
  WiFi.scanDelete();
  return bestSsid;
}

void connectWifi() {
  g_lastWifiTryMs = millis();
  if (g_cfg.ssid[0] != '\0') {
    g_activeSsid = String(g_cfg.ssid);
    Serial.printf("[wifi] connecting to configured SSID: %s\n", g_cfg.ssid);
    WiFi.begin(g_cfg.ssid, g_cfg.pass);
    return;
  }
  String found = discoverOpenPisoWifi();
  if (found.length() > 0) {
    g_activeSsid = found;
    Serial.printf("[wifi] auto-discovered SSID: %s\n", found.c_str());
    WiFi.begin(found.c_str(), "");
  } else {
    Serial.println("[wifi] no OpenPisoWiFi-* hotspot found yet; will retry");
  }
}

String extractJsonString(const String& json, const char* key) {
  String needle = String("\"") + key + "\":\"";
  int idx = json.indexOf(needle);
  if (idx < 0) return "";
  int start = idx + needle.length();
  int end = json.indexOf('"', start);
  if (end < 0) return "";
  return json.substring(start, end);
}

bool httpRequest(const String& method, const String& path, const String& payload, String& outBody) {
  if (WiFi.status() != WL_CONNECTED) return false;
  WiFiClient client;
  HTTPClient http;
  String url = String("http://") + ROUTER_HOST + ":" + String(ROUTER_PORT) + path;
  if (!http.begin(client, url)) return false;

  http.setTimeout(3000);
  http.addHeader("X-Coinbox-Key", g_cfg.secret);
  if (method == "POST") {
    http.addHeader("Content-Type", "application/json");
  }

  int code = (method == "POST") ? http.POST(payload) : http.GET();
  if (code > 0) {
    outBody = http.getString();
    g_lastHttpOkMs = millis();
  }
  http.end();
  return (code >= 200 && code < 300);
}

void checkAndApplyOta(const String& otaId) {
  if (otaId.length() == 0 || g_slotOpen) return;
  if (otaId == String(g_cfg.lastOtaId)) return;

  Serial.printf("[ota] new firmware staged (%s) — starting HTTP OTA...\n", otaId.c_str());
  setRelay(false);

  // Record otaId before flashing so we do not loop if the same image stays staged
  strncpy(g_cfg.lastOtaId, otaId.c_str(), sizeof(g_cfg.lastOtaId) - 1);
  g_cfg.lastOtaId[sizeof(g_cfg.lastOtaId) - 1] = '\0';
  saveConfig();

  WiFiClient client;
  ESPhttpUpdate.setLedPin(LED_BUILTIN, LOW);
  ESPhttpUpdate.rebootOnUpdate(true);
  String url = String("http://") + ROUTER_HOST + ":" + String(ROUTER_PORT) + "/api/ota?key=" + String(g_cfg.secret);
  t_httpUpdate_return ret = ESPhttpUpdate.update(client, url);
  if (ret == HTTP_UPDATE_FAILED) {
    Serial.printf("[ota] failed (%d): %s\n", ESPhttpUpdate.getLastError(), ESPhttpUpdate.getLastErrorString().c_str());
    // Clear lastOtaId so a future retry is possible after fixing the image
    g_cfg.lastOtaId[0] = '\0';
    saveConfig();
  }
}

void pollSlotState() {
  String body;
  String path = "/api/coin-slot/state?deviceId=" + g_deviceId;
  if (httpRequest("GET", path, "", body)) {
    bool open = body.indexOf("\"open\":true") >= 0;
    if (open != g_slotOpen) {
      setRelay(open);
      Serial.printf("[slot] power -> %s\n", open ? "ON" : "OFF");
    }
    String otaId = extractJsonString(body, "ota_id");
    if (otaId.length() > 0 && !g_slotOpen) {
      checkAndApplyOta(otaId);
    }
  }
}

void sendHeartbeat() {
  String payload = "{\"deviceId\":\"" + g_deviceId +
                   "\",\"fw\":\"" + FW_VERSION +
                   "\",\"rssi\":" + String(WiFi.RSSI()) + "}";
  String body;
  if (httpRequest("POST", "/api/heartbeat", payload, body)) {
    String otaId = extractJsonString(body, "ota_id");
    if (otaId.length() > 0 && !g_slotOpen) {
      checkAndApplyOta(otaId);
    }
  }
}

void sendCoinPayment(uint32_t pesos) {
  String payload = "{\"deviceId\":\"" + g_deviceId + "\",\"pesos\":" + String(pesos) + "}";
  String body;
  if (httpRequest("POST", "/api/coin-payment", payload, body)) {
    Serial.printf("[coin] reported %u PHP OK\n", pesos);
  } else {
    Serial.printf("[coin] FAILED to report %u PHP\n", pesos);
  }
}

void handleSerialCommand(String cmd) {
  cmd.trim();
  if (cmd.length() == 0) return;

  if (cmd.startsWith("SET_SSID=")) {
    String v = cmd.substring(9);
    v.trim();
    memset(g_cfg.ssid, 0, sizeof(g_cfg.ssid));
    strncpy(g_cfg.ssid, v.c_str(), sizeof(g_cfg.ssid) - 1);
    saveConfig();
    Serial.printf("OK SET_SSID=%s\n", g_cfg.ssid);
  } else if (cmd.startsWith("SET_PASS=")) {
    String v = cmd.substring(9);
    v.trim();
    memset(g_cfg.pass, 0, sizeof(g_cfg.pass));
    strncpy(g_cfg.pass, v.c_str(), sizeof(g_cfg.pass) - 1);
    saveConfig();
    Serial.println("OK SET_PASS");
  } else if (cmd.startsWith("SET_SECRET=")) {
    String v = cmd.substring(11);
    v.trim();
    if (v.length() > 0) {
      memset(g_cfg.secret, 0, sizeof(g_cfg.secret));
      strncpy(g_cfg.secret, v.c_str(), sizeof(g_cfg.secret) - 1);
      saveConfig();
      Serial.println("OK SET_SECRET");
    }
  } else if (cmd == "GET_INFO") {
    Serial.printf("{\"deviceId\":\"%s\",\"fw\":\"%s\",\"ssid\":\"%s\",\"activeSsid\":\"%s\",\"ip\":\"%s\",\"otaId\":\"%s\"}\n",
                  g_deviceId.c_str(), FW_VERSION, g_cfg.ssid, g_activeSsid.c_str(),
                  WiFi.localIP().toString().c_str(), g_cfg.lastOtaId);
  } else if (cmd == "REBOOT") {
    Serial.println("OK REBOOT");
    delay(100);
    ESP.restart();
  }
}

void pollSerial() {
  while (Serial.available()) {
    char c = (char)Serial.read();
    if (c == '\r') continue;
    if (c == '\n') {
      handleSerialCommand(g_serialLine);
      g_serialLine = "";
    } else if (g_serialLine.length() < 120) {
      g_serialLine += c;
    }
  }
}

void setup() {
  Serial.begin(115200);
  delay(100);
  Serial.println("\n=== OpenPisoWiFi NodeMCU Coinbox v" + String(FW_VERSION) + " ===");

  pinMode(PIN_COIN_RELAY, OUTPUT);
  setRelay(false); // Always OFF at boot

  pinMode(PIN_COIN_PULSE, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(PIN_COIN_PULSE), onCoinPulse, FALLING);

  loadConfig();

  uint8_t mac[6];
  WiFi.macAddress(mac);
  char idBuf[24];
  snprintf(idBuf, sizeof(idBuf), "ESP-%02X%02X%02X", mac[3], mac[4], mac[5]);
  g_deviceId = String(idBuf);
  Serial.printf("[init] deviceId=%s\n", g_deviceId.c_str());

  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.persistent(false);
  connectWifi();

  g_lastHttpOkMs = millis();
}

void loop() {
  unsigned long now = millis();

  pollSerial();

  // Reconnect / re-scan if Wi-Fi is not connected
  if (WiFi.status() != WL_CONNECTED && (now - g_lastWifiTryMs >= WIFI_RETRY_MS)) {
    connectWifi();
  }

  // Check if a coin pulse burst has finished
  uint32_t pulses = 0;
  bool invalid = false;
  noInterrupts();
  if (g_pulseCount > 0 && (now - g_lastPulseMs) >= COIN_BURST_END_MS) {
    pulses = g_pulseCount;
    invalid = g_burstInvalid;
    g_pulseCount = 0;
    g_burstInvalid = false;
  }
  interrupts();

  if (pulses > 0) {
    if (invalid) {
      Serial.printf("[coin] rejected noisy burst (%u pulses)\n", pulses);
    } else {
      sendCoinPayment(pulses);
    }
  }

  // Poll slot state
  if (now - g_lastPollMs >= POLL_INTERVAL_MS) {
    g_lastPollMs = now;
    pollSlotState();
  }

  // Periodic heartbeat
  if (now - g_lastHeartbeatMs >= HEARTBEAT_INTERVAL_MS) {
    g_lastHeartbeatMs = now;
    sendHeartbeat();
  }

  // HTTP watchdog: reboot if unable to reach router for 3 minutes
  if (now - g_lastHttpOkMs >= WATCHDOG_TIMEOUT_MS) {
    Serial.println("[watchdog] no HTTP response for 3 min — rebooting");
    setRelay(false);
    delay(200);
    ESP.restart();
  }
}
