/*
 * OpenPisoWiFi ESP8266 / NodeMCU Coinbox Controller
 * License: MIT
 *
 * Features:
 * - Connects to the OpenPisoWiFi router over Wi-Fi (10.0.0.1:9000)
 * - Controls coin-acceptor power via relay (OFF at boot, ON only when slot is open)
 * - Interrupt-driven falling-edge coin pulse counter with electrical-noise rejection
 * - Polls /api/coin-slot/state, posts /api/coin-payment and /api/heartbeat
 * - 3-minute HTTP watchdog auto-reboot + optional HTTP OTA (/api/ota)
 */

#include <ESP8266WiFi.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266httpUpdate.h>
#include <WiFiClient.h>

// --- Configuration ---
static const char* WIFI_SSID      = "OpenPisoWiFi-0001"; // Update to your router SSID
static const char* WIFI_PASS      = "";                  // Open hotspot or WPA2 key
static const char* ROUTER_HOST    = "10.0.0.1";
static const uint16_t ROUTER_PORT = 9000;
static const char* COINBOX_SECRET = "openwifi-local-key";
static const char* FW_VERSION     = "1.0.0";

// --- GPIO Pinout (NodeMCU v2 / ESP-12E) ---
static const uint8_t PIN_COIN_PULSE = D5; // GPIO14 (INPUT_PULLUP, falling edge from coin acceptor)
static const uint8_t PIN_COIN_RELAY = D6; // GPIO12 (Relay / MOSFET controlling 12V coin slot power)
static const bool RELAY_ACTIVE_HIGH = true;

// --- Pulse timing thresholds (milliseconds) ---
static const unsigned long MIN_PULSE_GAP_MS = 25;   // Reject spikes faster than 25ms (EMI/noise)
static const unsigned long COIN_BURST_END_MS = 250; // Commit pulse burst after 250ms idle

// --- Intervals ---
static const unsigned long POLL_INTERVAL_MS      = 500;
static const unsigned long HEARTBEAT_INTERVAL_MS = 30000;
static const unsigned long WATCHDOG_TIMEOUT_MS   = 180000; // 3 minutes without HTTP success

volatile uint32_t g_pulseCount   = 0;
volatile uint32_t g_lastPulseMs  = 0;
volatile bool     g_burstInvalid = false;

bool g_slotOpen = false;
unsigned long g_lastPollMs      = 0;
unsigned long g_lastHeartbeatMs = 0;
unsigned long g_lastHttpOkMs    = 0;
String g_deviceId;

void setRelay(bool on) {
  digitalWrite(PIN_COIN_RELAY, (on == RELAY_ACTIVE_HIGH) ? HIGH : LOW);
  g_slotOpen = on;
}

void IRAM_ATTR onCoinPulse() {
  if (!g_slotOpen) return;
  uint32_t now = millis();
  uint32_t gap = now - g_lastPulseMs;
  if (g_pulseCount > 0 && gap < MIN_PULSE_GAP_MS) {
    // Electrical noise / contact bounce spike
    g_burstInvalid = true;
    return;
  }
  g_pulseCount++;
  g_lastPulseMs = now;
}

bool httpRequest(const String& method, const String& path, const String& payload, String& outBody) {
  if (WiFi.status() != WL_CONNECTED) return false;
  WiFiClient client;
  HTTPClient http;
  String url = String("http://") + ROUTER_HOST + ":" + String(ROUTER_PORT) + path;
  if (!http.begin(client, url)) return false;

  http.setTimeout(3000);
  http.addHeader("X-Coinbox-Key", COINBOX_SECRET);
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

void pollSlotState() {
  String body;
  String path = "/api/coin-slot/state?deviceId=" + g_deviceId;
  if (httpRequest("GET", path, "", body)) {
    bool open = body.indexOf("\"open\":true") >= 0;
    if (open != g_slotOpen) {
      setRelay(open);
      Serial.printf("[slot] power -> %s\n", open ? "ON" : "OFF");
    }
  }
}

void sendHeartbeat() {
  String payload = "{\"deviceId\":\"" + g_deviceId +
                   "\",\"fw\":\"" + FW_VERSION +
                   "\",\"rssi\":" + String(WiFi.RSSI()) + "}";
  String body;
  httpRequest("POST", "/api/heartbeat", payload, body);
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

void setup() {
  Serial.begin(115200);
  Serial.println("\n=== OpenPisoWiFi NodeMCU Coinbox ===");

  pinMode(PIN_COIN_RELAY, OUTPUT);
  setRelay(false); // Always OFF at boot

  pinMode(PIN_COIN_PULSE, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(PIN_COIN_PULSE), onCoinPulse, FALLING);

  uint8_t mac[6];
  WiFi.macAddress(mac);
  char idBuf[24];
  snprintf(idBuf, sizeof(idBuf), "ESP-%02X%02X%02X", mac[3], mac[4], mac[5]);
  g_deviceId = String(idBuf);

  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.persistent(false);
  WiFi.begin(WIFI_SSID, WIFI_PASS);

  g_lastHttpOkMs = millis();
}

void loop() {
  unsigned long now = millis();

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
