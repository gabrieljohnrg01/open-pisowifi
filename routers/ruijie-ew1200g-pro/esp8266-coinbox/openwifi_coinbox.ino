/*
 * OpenPisoWiFi ESP8266 / NodeMCU Coinbox Controller (v1.2.0)
 *
 * Features:
 * - Auto-discovers open "OpenPisoWiFi-*" SSIDs or uses EEPROM-saved SSID/secret
 * - Live remote GPIO configuration from router /admin (Pulse Pin, Relay Pin, Active-HIGH/LOW)
 * - USB Serial configurator (115200 baud): SET_SSID, SET_PASS, SET_SECRET, GET_INFO, REBOOT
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
static const char* FW_VERSION         = "1.2.10";
static const char* AUTO_SSID_PREFIX   = "OpenPisoWiFi-";

// Default NodeMCU v2 GPIOs: D5=GPIO14 (Pulse), D6=GPIO12 (Relay)
static const uint8_t DEFAULT_PULSE_PIN = 14;
static const uint8_t DEFAULT_RELAY_PIN = 12;

// --- Pulse timing thresholds ---
static const uint32_t MIN_PULSE_GAP_US         = 25000UL; // 25ms spike rejection (IRAM-safe micros)
static const unsigned long COIN_BURST_END_MS   = 250;     // Commit pulse burst after 250ms idle

// --- Intervals ---
static const unsigned long POLL_INTERVAL_MS      = 1500;
static const unsigned long HEARTBEAT_INTERVAL_MS = 15000;
static const unsigned long WIFI_RETRY_MS         = 20000;
static const unsigned long WATCHDOG_TIMEOUT_MS   = 180000; // 3 minutes without HTTP success

// --- Persistent EEPROM Config ---
struct CoinboxConfig {
  char magic[4];          // "OPW2"
  char ssid[33];          // Empty = auto-discover strongest open OpenPisoWiFi-*
  char pass[65];          // Empty = open Wi-Fi
  char secret[48];        // X-Coinbox-Key header
  char lastOtaId[20];     // Last applied OTA ID
  uint8_t pulsePin;       // GPIO number (e.g. 14=D5, 12=D6, 13=D7, 4=D2, 5=D1)
  uint8_t relayPin;       // GPIO number or 255=disabled
  uint8_t relayActiveHigh;// 1=Active-HIGH, 0=Active-LOW
};

static CoinboxConfig g_cfg;
static String g_activeSsid;
static String g_serialLine;

volatile uint32_t g_pulseCount   = 0;
volatile uint32_t g_lastPulseUs  = 0;
volatile bool     g_burstInvalid = false;

uint32_t g_totalPulses = 0;
uint8_t g_attachedPulsePin = 255;
bool g_slotOpen = false;
unsigned long g_lastPollMs      = 0;
unsigned long g_lastHeartbeatMs = 0;
unsigned long g_lastHttpOkMs    = 0;
unsigned long g_lastWifiTryMs   = 0;
String g_deviceId;

bool isValidPulseGpio(uint8_t pin) {
  // All interrupt-capable NodeMCU GPIOs: D1(5), D2(4), D3(0), D4(2), D5(14), D6(12), D7(13), D8(15)
  return (pin == 0 || pin == 2 || pin == 4 || pin == 5 || pin == 12 || pin == 13 || pin == 14 || pin == 15);
}

bool isValidRelayGpio(uint8_t pin) {
  // All NodeMCU output GPIOs: D0(16) through D8(15)
  return (pin == 16 || isValidPulseGpio(pin));
}

void setRelay(bool on) {
  g_slotOpen = on;
  if (g_cfg.relayPin != 255 && isValidRelayGpio(g_cfg.relayPin)) {
    bool high = (on == (g_cfg.relayActiveHigh != 0));
    digitalWrite(g_cfg.relayPin, high ? HIGH : LOW);
  }
}

void IRAM_ATTR onCoinPulse() {
  if (!g_slotOpen) return;
  uint32_t nowUs = micros();
  uint32_t gapUs = nowUs - g_lastPulseUs;
  if (g_pulseCount > 0 && gapUs < MIN_PULSE_GAP_US) {
    g_burstInvalid = true;
    return;
  }
  g_pulseCount++;
  g_lastPulseUs = nowUs;
}

void applyGpioPins() {
  if (g_attachedPulsePin != 255) {
    detachInterrupt(digitalPinToInterrupt(g_attachedPulsePin));
    g_attachedPulsePin = 255;
  }
  if (!isValidPulseGpio(g_cfg.pulsePin)) g_cfg.pulsePin = DEFAULT_PULSE_PIN;
  if (g_cfg.relayPin != 255 && !isValidRelayGpio(g_cfg.relayPin)) g_cfg.relayPin = DEFAULT_RELAY_PIN;
  if (g_cfg.relayPin == g_cfg.pulsePin) g_cfg.relayPin = 255;

  if (g_cfg.relayPin != 255) {
    pinMode(g_cfg.relayPin, OUTPUT);
    setRelay(g_slotOpen);
  }
  pinMode(g_cfg.pulsePin, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(g_cfg.pulsePin), onCoinPulse, FALLING);
  g_attachedPulsePin = g_cfg.pulsePin;
  Serial.printf("[gpio] pulse=GPIO%u relay=%u activeHigh=%u\n",
                g_cfg.pulsePin, g_cfg.relayPin, g_cfg.relayActiveHigh);
}

void saveConfig() {
  memcpy(g_cfg.magic, "OPW2", 4);
  EEPROM.put(0, g_cfg);
  EEPROM.commit();
}

void loadConfig() {
  EEPROM.begin(sizeof(CoinboxConfig) + 16);
  EEPROM.get(0, g_cfg);
  if (memcmp(g_cfg.magic, "OPW2", 4) != 0) {
    // Preserve OPW1 SSID/secret if upgrading from v1.1.0
    bool hadV1 = (memcmp(g_cfg.magic, "OPW1", 4) == 0);
    if (!hadV1) {
      memset(&g_cfg, 0, sizeof(g_cfg));
      strncpy(g_cfg.secret, DEFAULT_SECRET, sizeof(g_cfg.secret) - 1);
    }
    memcpy(g_cfg.magic, "OPW2", 4);
    g_cfg.pulsePin = DEFAULT_PULSE_PIN;
    g_cfg.relayPin = DEFAULT_RELAY_PIN;
    g_cfg.relayActiveHigh = 1;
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
  WiFi.disconnect(false);
  delay(50);
  if (g_cfg.ssid[0] != '\0') {
    g_activeSsid = String(g_cfg.ssid);
    Serial.printf("[wifi] connecting to configured SSID: %s\n", g_cfg.ssid);
    if (g_cfg.pass[0] != '\0') {
      WiFi.begin(g_cfg.ssid, g_cfg.pass);
    } else {
      WiFi.begin(g_cfg.ssid);
    }
    return;
  }
  String found = discoverOpenPisoWifi();
  if (found.length() > 0) {
    g_activeSsid = found;
    Serial.printf("[wifi] auto-discovered SSID: %s (open)\n", found.c_str());
    WiFi.begin(found.c_str());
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

int extractJsonInt(const String& json, const char* key, int fallback) {
  String needle = String("\"") + key + "\":";
  int idx = json.indexOf(needle);
  if (idx < 0) return fallback;
  int start = idx + needle.length();
  while (start < (int)json.length() && json[start] == ' ') start++;
  if (start >= (int)json.length()) return fallback;
  char c = json[start];
  if (c != '-' && (c < '0' || c > '9')) return fallback;
  return json.substring(start).toInt();
}

void syncPinsFromJson(const String& body) {
  int pp = extractJsonInt(body, "pulse_pin", -1);
  int rp = extractJsonInt(body, "relay_pin", -1);
  bool hasAh = (body.indexOf("\"relay_active_high\":") >= 0);
  uint8_t ah = (body.indexOf("\"relay_active_high\":false") >= 0) ? 0 : 1;

  bool changed = false;
  if (pp >= 0 && isValidPulseGpio((uint8_t)pp) && g_cfg.pulsePin != (uint8_t)pp) {
    g_cfg.pulsePin = (uint8_t)pp;
    changed = true;
  }
  if (rp >= 0 && (rp == 255 || isValidRelayGpio((uint8_t)rp)) && g_cfg.relayPin != (uint8_t)rp) {
    g_cfg.relayPin = (uint8_t)rp;
    changed = true;
  }
  if (hasAh && g_cfg.relayActiveHigh != ah) {
    g_cfg.relayActiveHigh = ah;
    changed = true;
  }
  if (changed) {
    saveConfig();
    applyGpioPins();
  }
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
  client.stop();
  return (code >= 200 && code < 300);
}

void checkAndApplyOta(const String& otaId) {
  if (otaId.length() == 0 || g_slotOpen) return;
  if (otaId == String(g_cfg.lastOtaId)) return;

  Serial.printf("[ota] new firmware staged (%s) — starting HTTP OTA...\n", otaId.c_str());
  setRelay(false);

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
    g_cfg.lastOtaId[0] = '\0';
    saveConfig();
  }
}

void pollSlotState() {
  String body;
  String path = "/api/coin-slot/state?deviceId=" + g_deviceId;
  if (httpRequest("GET", path, "", body)) {
    syncPinsFromJson(body);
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
                   "\",\"rssi\":" + String(WiFi.RSSI()) +
                   ",\"pulse_pin\":" + String(g_cfg.pulsePin) +
                   ",\"relay_pin\":" + String(g_cfg.relayPin) +
                   ",\"relay_active_high\":" + String(g_cfg.relayActiveHigh ? "true" : "false") +
                   ",\"pulses\":" + String(g_totalPulses) + "}";
  String body;
  if (httpRequest("POST", "/api/heartbeat", payload, body)) {
    syncPinsFromJson(body);
    String otaId = extractJsonString(body, "ota_id");
    if (otaId.length() > 0 && !g_slotOpen) {
      checkAndApplyOta(otaId);
    }
  }
}

void sendCoinPayment(uint32_t pesos) {
  g_totalPulses += pesos;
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
    Serial.printf("{\"deviceId\":\"%s\",\"fw\":\"%s\",\"ssid\":\"%s\",\"activeSsid\":\"%s\",\"ip\":\"%s\",\"pulsePin\":%u,\"relayPin\":%u,\"activeHigh\":%u}\n",
                  g_deviceId.c_str(), FW_VERSION, g_cfg.ssid, g_activeSsid.c_str(),
                  WiFi.localIP().toString().c_str(), g_cfg.pulsePin, g_cfg.relayPin, g_cfg.relayActiveHigh);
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

static WiFiEventHandler g_evConn;
static WiFiEventHandler g_evDisc;
static WiFiEventHandler g_evIp;

void setup() {
  Serial.begin(115200);
  delay(100);
  Serial.println("\n=== OpenPisoWiFi NodeMCU Coinbox v" + String(FW_VERSION) + " ===");

  loadConfig();
  g_slotOpen = false;
  applyGpioPins();

  uint8_t mac[6];
  WiFi.macAddress(mac);
  char idBuf[24];
  snprintf(idBuf, sizeof(idBuf), "ESP-%02X%02X%02X", mac[3], mac[4], mac[5]);
  g_deviceId = String(idBuf);
  Serial.printf("[init] deviceId=%s\n", g_deviceId.c_str());

  g_evConn = WiFi.onStationModeConnected([](const WiFiEventStationModeConnected& e) {
    Serial.printf("[wifi-ev] associated ssid=%s ch=%u\n", e.ssid.c_str(), e.channel);
  });
  g_evDisc = WiFi.onStationModeDisconnected([](const WiFiEventStationModeDisconnected& e) {
    Serial.printf("[wifi-ev] disconnected reason=%d\n", (int)e.reason);
  });
  g_evIp = WiFi.onStationModeGotIP([](const WiFiEventStationModeGotIP& e) {
    Serial.printf("[wifi-ev] got IP=%s\n", e.ip.toString().c_str());
  });

  WiFi.mode(WIFI_STA);
  WiFi.setPhyMode(WIFI_PHY_MODE_11G);
  WiFi.setOutputPower(20.5);
  WiFi.setSleepMode(WIFI_NONE_SLEEP);
  WiFi.setAutoReconnect(true);
  WiFi.persistent(false);
  connectWifi();

  g_lastHttpOkMs = millis();
}

static bool g_wasConnected = false;

void loop() {
  unsigned long now = millis();

  pollSerial();

  if (WiFi.status() == WL_CONNECTED) {
    if (!g_wasConnected) {
      g_wasConnected = true;
      Serial.printf("[wifi] connected! IP=%s RSSI=%d\n", WiFi.localIP().toString().c_str(), WiFi.RSSI());
      g_lastHeartbeatMs = 0;
      sendHeartbeat();
    }
  } else {
    g_wasConnected = false;
    if (now - g_lastWifiTryMs >= WIFI_RETRY_MS) {
      connectWifi();
    }
  }

  uint32_t pulses = 0;
  bool invalid = false;
  uint32_t nowUs = micros();
  noInterrupts();
  if (g_pulseCount > 0 && (nowUs - g_lastPulseUs) >= (COIN_BURST_END_MS * 1000UL)) {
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

  if (now - g_lastPollMs >= POLL_INTERVAL_MS) {
    g_lastPollMs = now;
    pollSlotState();
  }

  if (now - g_lastHeartbeatMs >= HEARTBEAT_INTERVAL_MS) {
    g_lastHeartbeatMs = now;
    sendHeartbeat();
  }

  if (millis() - g_lastHttpOkMs >= WATCHDOG_TIMEOUT_MS) {
    Serial.println("[watchdog] no HTTP response for 3 min — rebooting");
    setRelay(false);
    delay(200);
    ESP.restart();
  }
}
