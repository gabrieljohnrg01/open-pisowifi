#!/usr/bin/env node
/**
 * OpenPisoWiFi Local Browser Simulator (No Router or ESP8266 Needed!)
 * Serves the real rootfs/www/ portals on http://127.0.0.1:8080/
 * and simulates the OpenWrt CGI APIs + a virtual ESP8266 coinbox.
 */

import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WWW_DIR = path.resolve(__dirname, '../common/rootfs/www');
const PORT = Number(process.env.PORT || 8080);

// Simulated router state
const state = {
  title: 'OpenPisoWiFi (Simulator)',
  admin_username: 'admin',
  admin_password: 'admin',
  operator_username: 'operator',
  operator_password: 'operator',
  anti_tether: true,
  anti_vpn: true,
  adult_shield: false,
  gpio: { chip: 'gpiochip0', pulse_pin: 12, relay_pin: 11, relay_active_high: true, powercut: true },
  rates: [
    { pesos: 1, minutes: 10, down_kbps: 5120, up_kbps: 2048, data_mb: 0 },
    { pesos: 5, minutes: 60, down_kbps: 10240, up_kbps: 5120, data_mb: 0 },
    { pesos: 10, minutes: 180, down_kbps: 15360, up_kbps: 5120, data_mb: 0 },
    { pesos: 20, minutes: 480, down_kbps: 20480, up_kbps: 10240, data_mb: 0 },
  ],
  sessions: new Map(), // mac -> { mac, ip, state, expiresAt, remainingSec, down_kbps, up_kbps, bytes_used }
  vouchers: new Map([
    ['WIFI-TEST01', { code: 'WIFI-TEST01', minutes: 60, pesos: 5, down_kbps: 10240, up_kbps: 5120 }],
  ]),
  sales: [], // { ts, mac, source, pesos, minutes }
  slot: { mac: '', pesos: 0, expiresAt: 0 },
  simOperatorCredits: 5,
  cloud: { linked: false, email: '', name: '', password: '' },
  license: {
    active: process.env.SIM_LICENSED === '1',
    expired: false,
    plan: 'yearly',
    hw_id: 'OPW-SIM0-1234-ABCD',
    operator: process.env.SIM_LICENSED === '1' ? 'Demo Operator' : '',
    issued_at: process.env.SIM_LICENSED === '1' ? Math.floor(Date.now() / 1000) : 0,
    expires_at: process.env.SIM_LICENSED === '1' ? Math.floor(Date.now() / 1000) + 365 * 86400 : 0,
  },
};

const DEMO_MAC = 'aa:bb:cc:11:22:33';
const DEMO_IP = '10.0.0.42';

const nowSec = () => Math.floor(Date.now() / 1000);

function remainingOf(s) {
  if (!s) return 0;
  if (s.state === 'active') return Math.max(0, s.expiresAt - nowSec());
  if (s.state === 'paused') return s.remainingSec;
  return 0;
}

function rateForPesos(pesos) {
  let best = { minutes: pesos * 10, down_kbps: 10240, up_kbps: 5120 };
  for (const r of state.rates) {
    if (pesos >= r.pesos && r.pesos > 0) {
      const calc = Math.floor((pesos * r.minutes) / r.pesos);
      if (calc >= best.minutes) best = { minutes: calc, down_kbps: r.down_kbps, up_kbps: r.up_kbps };
    }
  }
  return best;
}

function grantTime(mac, ip, addMin, down, up) {
  const cur = state.sessions.get(mac);
  const rem = remainingOf(cur) + addMin * 60;
  state.sessions.set(mac, {
    mac, ip, state: 'active',
    expiresAt: nowSec() + rem,
    remainingSec: rem,
    down_kbps: down, up_kbps: up,
    bytes_used: cur ? cur.bytes_used : 0,
  });
}

function readJson(req) {
  return new Promise((resolve) => {
    let data = '';
    req.on('data', (c) => { data += c; });
    req.on('end', () => {
      try { resolve(data ? JSON.parse(data) : {}); }
      catch { resolve({}); }
    });
  });
}

function sendJson(res, status, obj) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(obj));
}

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.svg': 'image/svg+xml',
};

const COINBOX_SIM_HTML = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Virtual ESP8266 Coinbox</title><link rel="stylesheet" href="/assets/portal.css"></head>
<body><main class="container">
  <header class="header"><h1>Virtual ESP8266 Coinbox</h1><span id="relay" class="badge badge-off">Relay: OFF</span></header>
  <section class="card status-card">
    <p class="hint">1) Open <a href="/" target="_blank" style="color:#60a5fa">Customer Portal</a> in another tab and click <strong>Insert Coin</strong>.<br>
    2) Watch Relay turn <strong>ON</strong>, then drop virtual coins below:</p>
    <div class="actions" style="margin-top:14px">
      <button class="btn btn-primary" onclick="drop(1)">Drop PHP 1</button>
      <button class="btn btn-success" onclick="drop(5)">Drop PHP 5</button>
      <button class="btn btn-warn" onclick="drop(10)">Drop PHP 10</button>
    </div>
    <p id="log" class="msg"></p>
  </section>
  <section class="card">
    <h2>Quick Links</h2>
    <p><a href="/" target="_blank" style="color:#60a5fa">Customer Portal (/)</a> &nbsp;|&nbsp;
       <a href="/admin" target="_blank" style="color:#60a5fa">Admin Panel (/admin)</a> (password: <code>admin</code>)<br>
       Sample voucher code: <code>WIFI-TEST01</code> (60 min)</p>
  </section>
</main>
<script>
async function poll(){
  const r = await (await fetch('/api/coin-slot/state')).json();
  const el = document.getElementById('relay');
  el.textContent = r.open ? 'Relay: ON (' + r.seconds_left + 's)' : 'Relay: OFF';
  el.className = 'badge ' + (r.open ? 'badge-on' : 'badge-off');
}
async function drop(p){
  const res = await fetch('/api/coin-payment', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({pesos:p}) });
  const d = await res.json();
  document.getElementById('log').textContent = res.ok ? ('Dropped PHP ' + p + ' (slot total: PHP ' + d.total_pesos + ')') : d.error;
}
setInterval(poll, 700); poll();
</script></body></html>`;

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://127.0.0.1:${PORT}`);
  const p = url.pathname;
  const action = url.searchParams.get('action') || '';

  // Virtual ESP8266 Coinbox UI
  if (p === '/sim-coinbox.html') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    return res.end(COINBOX_SIM_HTML);
  }

  // Coinbox endpoints
  if (p === '/api/coin-slot/state') {
    const left = Math.max(0, state.slot.expiresAt - nowSec());
    const open = Boolean(state.slot.mac && left > 0);
    return sendJson(res, 200, { open, seconds_left: open ? left : 0, pesos: state.slot.pesos });
  }
  if (p === '/api/coin-payment' && req.method === 'POST') {
    const body = await readJson(req);
    const left = Math.max(0, state.slot.expiresAt - nowSec());
    if (!state.slot.mac || left <= 0) return sendJson(res, 409, { error: 'Slot is closed — click Insert Coin in Customer Portal first!' });
    state.slot.pesos += Number(body.pesos || 0);
    state.slot.expiresAt = nowSec() + 60;
    return sendJson(res, 200, { ok: true, total_pesos: state.slot.pesos });
  }

  // Customer Portal API
  if (p === '/cgi-bin/api') {
    const s = state.sessions.get(DEMO_MAC);
    if (s && s.state === 'active' && remainingOf(s) === 0) state.sessions.delete(DEMO_MAC);
    if (action === 'status' || !action) {
      const cur = state.sessions.get(DEMO_MAC);
      const left = Math.max(0, state.slot.expiresAt - nowSec());
      const slotOwner = state.slot.mac === DEMO_MAC && (left > 0 || state.slot.pesos > 0) ? 'self' : 'none';
      return sendJson(res, 200, {
        title: state.title, wan_online: true, coinbox_online: true, mac: DEMO_MAC, ip: DEMO_IP,
        state: cur ? cur.state : 'disconnected',
        remaining_sec: remainingOf(cur),
        down_kbps: cur ? cur.down_kbps : 0,
        up_kbps: cur ? cur.up_kbps : 0,
        data_cap_bytes: 0,
        bytes_used: cur ? cur.bytes_used : 0,
        slot: { owner: slotOwner, seconds_left: left, pesos: slotOwner === 'self' ? state.slot.pesos : 0 },
        rates: state.rates,
      });
    }
    if (action === 'slot-open') {
      state.slot = { mac: DEMO_MAC, pesos: state.slot.mac === DEMO_MAC ? state.slot.pesos : 0, expiresAt: nowSec() + 60 };
      return sendJson(res, 200, { ok: true, seconds_left: 60, pesos: state.slot.pesos });
    }
    if (action === 'slot-close') {
      if (state.slot.mac === DEMO_MAC && state.slot.pesos === 0) {
        state.slot = { mac: '', pesos: 0, expiresAt: 0 };
      }
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'claim') {
      if (state.slot.mac !== DEMO_MAC || state.slot.pesos <= 0) {
        state.slot = { mac: '', pesos: 0, expiresAt: 0 };
        return sendJson(res, 400, { error: 'No coins inserted yet — drop coins in /sim-coinbox.html!' });
      }
      const pesos = state.slot.pesos;
      const r = rateForPesos(pesos);
      grantTime(DEMO_MAC, DEMO_IP, r.minutes, r.down_kbps, r.up_kbps);
      state.sales.push({ ts: nowSec(), mac: DEMO_MAC, source: 'coin', pesos, minutes: r.minutes });
      state.slot = { mac: '', pesos: 0, expiresAt: 0 };
      return sendJson(res, 200, { ok: true, pesos, minutes_added: r.minutes });
    }
    if (action === 'pause') {
      const cur = state.sessions.get(DEMO_MAC);
      if (!cur || cur.state !== 'active') return sendJson(res, 400, { error: 'No active session' });
      cur.remainingSec = remainingOf(cur);
      cur.state = 'paused';
      return sendJson(res, 200, { ok: true, state: 'paused', remaining_sec: cur.remainingSec });
    }
    if (action === 'resume') {
      const cur = state.sessions.get(DEMO_MAC);
      if (!cur || cur.state !== 'paused') return sendJson(res, 400, { error: 'No paused session' });
      cur.expiresAt = nowSec() + cur.remainingSec;
      cur.state = 'active';
      return sendJson(res, 200, { ok: true, state: 'active', remaining_sec: cur.remainingSec });
    }
    if (action === 'voucher') {
      const body = await readJson(req);
      const code = String(body.code || '').toUpperCase().trim();
      const v = state.vouchers.get(code);
      if (!v) return sendJson(res, 404, { error: 'Invalid or already used voucher (try WIFI-TEST01)' });
      state.vouchers.delete(code);
      grantTime(DEMO_MAC, DEMO_IP, v.minutes, v.down_kbps, v.up_kbps);
      state.sales.push({ ts: nowSec(), mac: DEMO_MAC, source: 'voucher', pesos: v.pesos, minutes: v.minutes });
      return sendJson(res, 200, { ok: true, code, minutes_added: v.minutes });
    }
    return sendJson(res, 400, { error: 'Unknown action' });
  }

  // Admin / Operator API
  if (p === '/cgi-bin/admin') {
    const auth = req.headers.authorization || '';
    let role = '';
    let username = '';
    if (auth === `Bearer ${state.admin_username}:${state.admin_password}`) { role = 'admin'; username = state.admin_username; }
    else if (state.cloud.linked && auth === `Bearer ${state.cloud.email}:${state.cloud.password}`) { role = 'admin'; username = state.cloud.email; }
    else if (auth === `Bearer ${state.operator_username}:${state.operator_password}`) { role = 'operator'; username = state.operator_username; }
    else return sendJson(res, 401, { error: 'Invalid username/email or password (simulator: admin/admin or linked cloud account)' });

    const body = req.method === 'POST' ? await readJson(req) : {};
    const needAdmin = () => {
      if (role !== 'admin') { sendJson(res, 403, { error: 'Admin access required' }); return false; }
      return true;
    };
    const licView = () => {
      const now = nowSec();
      const active = Boolean(state.license.active && state.license.expires_at > now);
      const expired = Boolean(state.license.expires_at > 0 && state.license.expires_at <= now);
      const days_left = active ? Math.ceil((state.license.expires_at - now) / 86400) : 0;
      return { ...state.license, active, expired, days_left };
    };
    const needLicense = () => {
      if (!licView().active) {
        sendJson(res, 402, { error: 'License required — activate this device in License Settings (1 credit / year) to make changes' });
        return false;
      }
      return true;
    };

    if (action === 'overview' || !action) {
      const now = nowSec();
      const d = new Date();
      const monthStart = Math.floor(new Date(d.getFullYear(), d.getMonth(), 1).getTime() / 1000);
      const total = state.sales.reduce((a, b) => a + b.pesos, 0);
      const monthly = state.sales.filter((x) => x.ts >= monthStart).reduce((a, b) => a + b.pesos, 0);
      const day24 = state.sales.filter((x) => x.ts >= now - 86400).reduce((a, b) => a + b.pesos, 0);
      return sendJson(res, 200, {
        platform: 'orangepi',
        version: 'dev',
        license: licView(),
        cloud: { linked: state.cloud.linked, email: state.cloud.email, name: state.cloud.name },
        role,
        username,
        accounts: { admin_username: state.admin_username, operator_username: state.operator_username },
        gpio: state.gpio,
        title: state.title,
        anti_tether: state.anti_tether,
        anti_vpn: state.anti_vpn,
        adult_shield: state.adult_shield,
        earnings: { total_pesos: total, monthly_pesos: monthly, last_24h_pesos: day24, transactions: state.sales.length },
        sessions: [...state.sessions.values()].map((s) => ({ ...s, remaining_sec: remainingOf(s) })),
        vouchers: [...state.vouchers.values()],
        rates: state.rates,
      });
    }
    if (action === 'cloud-link') {
      if (!needAdmin()) return;
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      if (!email.includes('@') || password.length < 4) {
        return sendJson(res, 400, { error: 'Enter a valid cloud email and password (simulator accepts any email + 4+ char password)' });
      }
      state.cloud = { linked: true, email, name: email.split('@')[0], password };
      return sendJson(res, 200, {
        ok: true,
        credits: state.simOperatorCredits,
        license_synced: false,
        cloud: { linked: true, email, name: state.cloud.name },
        license: licView(),
      });
    }
    if (action === 'cloud-unlink') {
      if (!needAdmin()) return;
      state.cloud = { linked: false, email: '', name: '', password: '' };
      return sendJson(res, 200, { ok: true, cloud: { linked: false, email: '', name: '' } });
    }
    if (action === 'license-activate') {
      if (!needAdmin()) return;
      const k = String(body.license_key || '').trim();
      if (!/^opw-.{11}$/.test(k)) {
        return sendJson(res, 400, { error: 'Enter a valid License Key (opw- followed by 11 characters)' });
      }
      const apiUrl = process.env.LICENSE_API_URL || 'https://open-pisowifi-license.gabrieljohnrg01.workers.dev';
      try {
        const r = await fetch(`${apiUrl}/api/v1/activate-key`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ license_key: k, hw_id: state.license.hw_id, platform: 'orangepi-sim' }),
        });
        const data = await r.json().catch(() => ({}));
        if (!r.ok || !data.ok) {
          return sendJson(res, r.status || 402, { error: data.error || 'License key rejected by server' });
        }
        state.license = {
          ...state.license,
          active: true,
          expired: false,
          operator: data.operator_name || 'Operator',
          issued_at: nowSec(),
          expires_at: Number(data.expires_at || (nowSec() + 365 * 86400)),
        };
        return sendJson(res, 200, { ok: true, license: licView() });
      } catch (e) {
        return sendJson(res, 503, { error: 'Unable to reach license server: ' + e.message });
      }
    }
    if (action === 'license-install-offline') {
      if (!needAdmin()) return;
      if (!String(body.token || '').trim().startsWith('OPW1.')) {
        return sendJson(res, 400, { error: 'Invalid offline token format (expected OPW1....)' });
      }
      const now = nowSec();
      state.license = {
        ...state.license,
        active: true,
        expired: false,
        operator: 'Offline Operator',
        issued_at: now,
        expires_at: now + 365 * 86400,
      };
      return sendJson(res, 200, { ok: true, license: licView() });
    }
    if (action === 'grant') {
      if (!needAdmin() || !needLicense()) return;
      grantTime(body.mac || DEMO_MAC, body.ip || DEMO_IP, Number(body.minutes || 60), 10240, 5120);
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'kick') {
      if (!needAdmin() || !needLicense()) return;
      state.sessions.delete(body.mac);
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'voucher-create') {
      if (!needLicense()) return;
      const code = 'WIFI-' + Math.random().toString(16).slice(2, 8).toUpperCase();
      state.vouchers.set(code, { code, minutes: Number(body.minutes || 60), pesos: Number(body.pesos || 5), down_kbps: 10240, up_kbps: 5120 });
      return sendJson(res, 200, { ok: true, code });
    }
    if (action === 'voucher-delete') {
      if (!needLicense()) return;
      state.vouchers.delete(body.code);
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'rates-save') {
      if (!needLicense()) return;
      if (!Array.isArray(body.rates)) return sendJson(res, 400, { error: 'rates array required' });
      state.rates = body.rates;
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'account-save' || action === 'password-save') {
      if (!needAdmin() || !needLicense()) return;
      const u = String(body.username || '').trim();
      const pw = String(body.new_password || '').trim();
      if (u && u.length < 3) return sendJson(res, 400, { error: 'Username must be at least 3 characters' });
      if (pw && pw.length < 4) return sendJson(res, 400, { error: 'Password must be at least 4 characters' });
      if (body.target === 'admin') {
        if (u) state.admin_username = u;
        if (pw) state.admin_password = pw;
      } else if (body.target === 'operator') {
        if (u) state.operator_username = u;
        if (pw) state.operator_password = pw;
      } else return sendJson(res, 400, { error: 'Invalid target' });
      return sendJson(res, 200, { ok: true, target: body.target });
    }
    if (action === 'gpio-save') {
      if (!needAdmin() || !needLicense()) return;
      const pPin = Number(body.pulse_pin);
      const rPin = Number(body.relay_pin);
      if (Number.isNaN(pPin) || Number.isNaN(rPin) || pPin === rPin) {
        return sendJson(res, 400, { error: 'Pulse pin and Relay pin must be valid and different' });
      }
      state.gpio = {
        chip: String(body.chip || 'gpiochip0'),
        pulse_pin: pPin,
        relay_pin: rPin,
        relay_active_high: body.relay_active_high !== false,
        powercut: body.powercut !== false,
      };
      return sendJson(res, 200, { ok: true });
    }
    if (action === 'toggle-antitether') {
      if (!needAdmin() || !needLicense()) return;
      state.anti_tether = Boolean(body.enabled);
      return sendJson(res, 200, { ok: true, anti_tether: state.anti_tether });
    }
    if (action === 'toggle-antivpn') {
      if (!needAdmin() || !needLicense()) return;
      state.anti_vpn = Boolean(body.enabled);
      return sendJson(res, 200, { ok: true, anti_vpn: state.anti_vpn });
    }
    if (action === 'toggle-shield') {
      if (!needAdmin() || !needLicense()) return;
      state.adult_shield = Boolean(body.enabled);
      return sendJson(res, 200, { ok: true, adult_shield: state.adult_shield });
    }
    if (action === 'check-update') {
      if (!needAdmin()) return;
      try {
        const r = await fetch('https://api.github.com/repos/gabrieljohnrg01/open-pisowifi/commits/main', {
          headers: { 'User-Agent': 'OpenPisoWiFi' },
        });
        if (!r.ok) return sendJson(res, 503, { error: 'Unable to reach update server' });
        const j = await r.json();
        const latest = String(j.sha || '').slice(0, 7);
        const message = String((j.commit && j.commit.message) || '').split('\n')[0];
        return sendJson(res, 200, { ok: true, current: 'dev', latest, up_to_date: false, message });
      } catch {
        return sendJson(res, 503, { error: 'Unable to reach update server (check internet)' });
      }
    }
    return sendJson(res, 400, { error: 'Unknown admin action' });
  }

  if (p === '/cgi-bin/flash') {
    const auth = req.headers.authorization || '';
    if (auth !== `Bearer ${state.admin_username}:${state.admin_password}`) return sendJson(res, 401, { error: 'Unauthorized' });
    return sendJson(res, 200, { ok: true, message: 'Simulator: firmware upload received (no real flash performed).' });
  }

  // Static files from rootfs/www
  const rel = p === '/' ? 'index.html' : p.replace(/^\/+/, '');
  let full = path.resolve(WWW_DIR, rel);
  if (full.startsWith(WWW_DIR) && fs.existsSync(full) && fs.statSync(full).isDirectory()) {
    full = path.join(full, 'index.html');
  }
  if (!full.startsWith(WWW_DIR) || !fs.existsSync(full) || fs.statSync(full).isDirectory()) {
    res.writeHead(404);
    return res.end('Not found');
  }
  res.writeHead(200, { 'Content-Type': MIME[path.extname(full)] || 'application/octet-stream' });
  fs.createReadStream(full).pipe(res);
});

server.listen(PORT, '127.0.0.1', () => {
  console.log(`OpenPisoWiFi Simulator running!`);
  console.log(`  Customer Portal:          http://127.0.0.1:${PORT}/`);
  console.log(`  Admin Panel (pass=admin): http://127.0.0.1:${PORT}/admin`);
  console.log(`  Virtual ESP8266 Coinbox:  http://127.0.0.1:${PORT}/sim-coinbox.html`);
});
