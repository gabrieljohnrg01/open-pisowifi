/**
 * OpenPisoWiFi Operator Credits & Yearly Licensing Server (Cloudflare Workers + D1)
 * - 1 Credit = 1 Year (365 days) per Hardware ID (HWID), renewable (+365 days).
 * - Unified Email + Password login for Operators & Super-Admin (zero #super URL).
 * - HttpOnly Secure Session Cookies (D1 sessions table) + Brevo 6-digit Email OTP.
 */

import { buildLicensePayload, signForUsign, packOfflineToken, hashPassword, verifyPassword } from './crypto.js';
import { CONSOLE_HTML } from './ui.js';

const HWID_RE = /^OPW-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$/;
const SESSION_TTL_SEC = 7 * 86400; // 7 days
const OTP_TTL_SEC = 10 * 60;       // 10 minutes

function nowSec() {
  return Math.floor(Date.now() / 1000);
}

function randomHex(bytesLen) {
  const buf = new Uint8Array(bytesLen);
  crypto.getRandomValues(buf);
  return [...buf].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function randomOtp6() {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return String(buf[0] % 1000000).padStart(6, '0');
}

function generateLicenseKey() {
  const U = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const L = 'abcdefghijkmnopqrstuvwxyz';
  const D = '23456789';
  const S = '!@#$%&*+=';
  const ALL = U + L + D + S;
  const pick = (str) => {
    const b = new Uint32Array(1);
    crypto.getRandomValues(b);
    return str[b[0] % str.length];
  };
  const chars = [pick(U), pick(L), pick(D), pick(S)];
  for (let i = 0; i < 7; i++) chars.push(pick(ALL));
  // Fisher-Yates shuffle
  for (let i = chars.length - 1; i > 0; i--) {
    const b = new Uint32Array(1);
    crypto.getRandomValues(b);
    const j = b[0] % (i + 1);
    [chars[i], chars[j]] = [chars[j], chars[i]];
  }
  return 'opw-' + chars.join('');
}

async function renewKeyOneYear(env, keyCode) {
  const k = await env.DB.prepare('SELECT * FROM license_keys WHERE key_code = ?').bind(keyCode).first();
  if (!k || !k.hw_id) return { ok: false, error: 'Key has not been activated on a device yet — activate it first, then renew' };
  const op = await env.DB.prepare('SELECT * FROM operators WHERE id = ?').bind(k.operator_id).first();
  if (!op) return { ok: false, error: 'Operator not found' };
  const now = nowSec();
  const days = Math.max(1, Number(env.LICENSE_DAYS || 365));
  const lic = await env.DB.prepare('SELECT * FROM licenses WHERE hw_id = ?').bind(k.hw_id).first();
  const curExp = Math.max(Number(k.expires_at || 0), lic ? Number(lic.expires_at || 0) : 0);
  const newExp = (curExp > now ? curExp : now) + days * 86400;
  const payload = buildLicensePayload({
    hwId: k.hw_id,
    operatorName: op.name,
    issuedAt: now,
    expiresAt: newExp,
    issuer: env.ISSUER || 'OpenPisoWiFi',
  });
  const sig = await signForUsign(payload, env.LICENSE_PRIVATE_KEY);
  await env.DB.batch([
    env.DB.prepare("UPDATE license_keys SET status = 'active', expires_at = ? WHERE key_code = ?").bind(newExp, keyCode),
    env.DB.prepare(
      `INSERT INTO licenses (hw_id, operator_id, device_label, platform, issued_at, expires_at, license_payload, license_sig, status, updated_at)
       VALUES (?, ?, ?, '', ?, ?, ?, ?, 'active', ?)
       ON CONFLICT(hw_id) DO UPDATE SET issued_at = excluded.issued_at, expires_at = excluded.expires_at,
         license_payload = excluded.license_payload, license_sig = excluded.license_sig, status = 'active', updated_at = excluded.updated_at`
    ).bind(k.hw_id, op.id, keyCode, now, newExp, payload, sig, now),
  ]);
  return { ok: true, expires_at: newExp };
}

async function mintKeys(env, operatorId, count) {
  const now = nowSec();
  const created = [];
  for (let i = 0; i < count; i++) {
    const k = generateLicenseKey();
    await env.DB.prepare(
      'INSERT INTO license_keys (key_code, operator_id, status, created_at) VALUES (?, ?, ?, ?)'
    ).bind(k, operatorId, 'unused', now).run();
    created.push(k);
  }
  return created;
}

function resolveCorsOrigin(req, env) {
  const origin = req.headers.get('Origin') || '';
  const allowed = [
    env.ALLOWED_ORIGIN || 'https://open-pisowifi.pages.dev',
    'http://127.0.0.1:8080',
    'http://localhost:8080',
  ];
  if (allowed.includes(origin) || /^https:\/\/[a-z0-9-]+\.open-pisowifi\.pages\.dev$/.test(origin)) {
    return origin;
  }
  return env.ALLOWED_ORIGIN || 'https://open-pisowifi.pages.dev';
}

function json(req, env, data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'Access-Control-Allow-Origin': resolveCorsOrigin(req, env),
      'Access-Control-Allow-Credentials': 'true',
      'Access-Control-Allow-Headers': 'Authorization, Content-Type',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
      'Vary': 'Origin',
      ...extraHeaders,
    },
  });
}

function getBearer(req) {
  const h = req.headers.get('Authorization') || '';
  return h.startsWith('Bearer ') ? h.slice(7).trim() : '';
}

function getCookie(req, name) {
  const raw = req.headers.get('Cookie') || '';
  for (const part of raw.split(';')) {
    const idx = part.indexOf('=');
    if (idx === -1) continue;
    if (part.slice(0, idx).trim() === name) return decodeURIComponent(part.slice(idx + 1).trim());
  }
  return '';
}

function sessionCookieHeader(sid, maxAge = SESSION_TTL_SEC) {
  return `opw_session=${encodeURIComponent(sid)}; Path=/; HttpOnly; Secure; SameSite=None; Max-Age=${maxAge}`;
}

function normHwid(raw) {
  return String(raw || '').trim().toUpperCase();
}

async function readJson(req) {
  try {
    return await req.json();
  } catch {
    return {};
  }
}

async function createSession(env, { role, operatorId = '', email }) {
  const sid = randomHex(32);
  const now = nowSec();
  await env.DB.prepare(
    'INSERT INTO sessions (id, role, operator_id, email, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?)'
  ).bind(sid, role, operatorId, email, now + SESSION_TTL_SEC, now).run();
  return sid;
}

async function getSession(req, env) {
  const sid = getCookie(req, 'opw_session');
  if (!sid) return null;
  const s = await env.DB.prepare('SELECT * FROM sessions WHERE id = ? AND expires_at > ?')
    .bind(sid, nowSec()).first();
  return s || null;
}

async function sendBrevoOtp(env, { toEmail, toName, code, purpose }) {
  if (!env.BREVO_API_KEY) {
    return { ok: false, error: 'Email service not configured yet (set BREVO_API_KEY secret in Wrangler)' };
  }
  const senderEmail = env.BREVO_SENDER_EMAIL || env.SUPER_ADMIN_EMAIL || 'gabrieljohnrg01@gmail.com';
  const senderName = env.BREVO_SENDER_NAME || 'OpenPisoWiFi';

  const titles = {
    login: 'Your OpenPisoWiFi Login Verification Code',
    register: 'Verify Your OpenPisoWiFi Account',
    reset: 'OpenPisoWiFi Password Reset Code',
  };
  const subject = titles[purpose] || 'OpenPisoWiFi Verification Code';
  const htmlContent = `
    <div style="font-family:Arial,sans-serif;max-width:480px;margin:0 auto;padding:24px;background:#0b132b;color:#f1f5f9;border-radius:12px;">
      <h2 style="margin:0 0 8px;color:#38bdf8;">OpenPisoWiFi</h2>
      <p style="margin:0 0 16px;color:#cbd5e1;">Hi ${String(toName || 'there').replace(/[<>&]/g, '')},</p>
      <p style="margin:0 0 16px;color:#cbd5e1;">Use this 6-digit verification code (valid for 10 minutes):</p>
      <div style="font-size:32px;font-weight:800;letter-spacing:8px;text-align:center;padding:14px;background:#050a18;border:1px solid #38bdf8;border-radius:10px;color:#38bdf8;">${code}</div>
      <p style="margin:16px 0 0;font-size:12px;color:#94a3b8;">If you did not request this code, you can safely ignore this email.</p>
    </div>`;

  const res = await fetch('https://api.brevo.com/v3/smtp/email', {
    method: 'POST',
    headers: {
      'api-key': env.BREVO_API_KEY,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    },
    body: JSON.stringify({
      sender: { name: senderName, email: senderEmail },
      to: [{ email: toEmail, name: toName || toEmail }],
      subject,
      htmlContent,
    }),
  });

  if (!res.ok) {
    const txt = await res.text().catch(() => '');
    return { ok: false, error: `Failed to send verification email (${res.status}): ${txt.slice(0, 120)}` };
  }
  return { ok: true };
}

async function issueOtp(env, { email, name, purpose }) {
  const now = nowSec();
  // Invalidate prior unused OTPs for this email + purpose
  await env.DB.prepare('UPDATE verification_codes SET used = 1 WHERE email = ? AND purpose = ? AND used = 0')
    .bind(email, purpose).run();
  const code = randomOtp6();
  await env.DB.prepare(
    'INSERT INTO verification_codes (email, purpose, code, attempts, expires_at, used, created_at) VALUES (?, ?, ?, 0, ?, 0, ?)'
  ).bind(email, purpose, code, now + OTP_TTL_SEC, now).run();

  const sent = await sendBrevoOtp(env, { toEmail: email, toName: name, code, purpose });
  if (!sent.ok) return sent;
  return { ok: true };
}

async function checkOtp(env, { email, purpose, code }) {
  const now = nowSec();
  const row = await env.DB.prepare(
    'SELECT * FROM verification_codes WHERE email = ? AND purpose = ? AND used = 0 AND expires_at > ? ORDER BY id DESC LIMIT 1'
  ).bind(email, purpose, now).first();
  if (!row) return { ok: false, error: 'Verification code expired or not found. Request a new code.' };
  if (row.attempts >= 5) {
    await env.DB.prepare('UPDATE verification_codes SET used = 1 WHERE id = ?').bind(row.id).run();
    return { ok: false, error: 'Too many failed attempts. Request a new code.' };
  }
  if (String(code || '').trim() !== row.code) {
    await env.DB.prepare('UPDATE verification_codes SET attempts = attempts + 1 WHERE id = ?').bind(row.id).run();
    return { ok: false, error: 'Incorrect verification code' };
  }
  await env.DB.prepare('UPDATE verification_codes SET used = 1 WHERE id = ?').bind(row.id).run();
  return { ok: true };
}

async function resolveOperator(req, env) {
  const sess = await getSession(req, env);
  if (sess && sess.role === 'operator' && sess.operator_id) {
    return env.DB.prepare('SELECT * FROM operators WHERE id = ? AND active = 1').bind(sess.operator_id).first();
  }
  const apiKey = getBearer(req);
  if (apiKey) {
    return env.DB.prepare('SELECT * FROM operators WHERE api_key = ? AND active = 1').bind(apiKey).first();
  }
  return null;
}

async function isSuperAdmin(req, env) {
  const sess = await getSession(req, env);
  if (sess && sess.role === 'super') return true;
  const tok = getBearer(req);
  return Boolean(env.SUPER_ADMIN_KEY && tok && tok === env.SUPER_ADMIN_KEY);
}

async function activateOrRenew(req, env, operator, { hwId, deviceLabel = '', platform = '', renew = false }) {
  if (!HWID_RE.test(hwId)) {
    return json(req, env, { error: 'Invalid Hardware ID format (expected OPW-XXXX-XXXX-XXXX)' }, 400);
  }
  if (!env.LICENSE_PRIVATE_KEY) {
    return json(req, env, { error: 'Server signing key not configured' }, 500);
  }

  const now = nowSec();
  const days = Math.max(1, Number(env.LICENSE_DAYS || 365));
  const durationSec = days * 86400;

  const existing = await env.DB.prepare('SELECT * FROM licenses WHERE hw_id = ?').bind(hwId).first();
  if (existing && existing.operator_id !== operator.id) {
    return json(req, env, { error: 'This Hardware ID is already registered to another operator' }, 409);
  }

  if (existing && !renew && existing.status === 'active' && existing.expires_at > now) {
    return json(req, env, {
      ok: true,
      renewed: false,
      already_active: true,
      hw_id: existing.hw_id,
      operator_name: operator.name,
      issued_at: existing.issued_at,
      expires_at: existing.expires_at,
      credits_left: operator.credits,
      license_payload: existing.license_payload,
      license_sig: existing.license_sig,
      offline_token: packOfflineToken(existing.license_payload, existing.license_sig),
    });
  }

  const deduct = await env.DB.prepare(
    'UPDATE operators SET credits = credits - 1 WHERE id = ? AND active = 1 AND credits >= 1'
  ).bind(operator.id).run();

  if (!deduct.meta || deduct.meta.changes < 1) {
    return json(req, env, { error: 'Insufficient credits (1 credit required for 1-year activation/renewal)' }, 402);
  }

  const updatedOp = await env.DB.prepare('SELECT credits FROM operators WHERE id = ?').bind(operator.id).first();
  const creditsLeft = updatedOp ? updatedOp.credits : 0;

  const baseStart = (existing && existing.expires_at > now) ? existing.expires_at : now;
  const expiresAt = baseStart + durationSec;

  const payload = buildLicensePayload({
    hwId,
    operatorName: operator.name,
    issuedAt: now,
    expiresAt,
    issuer: env.ISSUER || 'OpenPisoWiFi',
  });
  const sig = await signForUsign(payload, env.LICENSE_PRIVATE_KEY);
  const label = String(deviceLabel || (existing ? existing.device_label : '') || '').slice(0, 64);
  const plat = String(platform || (existing ? existing.platform : '') || '').slice(0, 32);
  const reason = existing ? 'Renew 1-year device license' : 'Activate 1-year device license';

  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO licenses (hw_id, operator_id, device_label, platform, issued_at, expires_at, license_payload, license_sig, status, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'active', ?)
       ON CONFLICT(hw_id) DO UPDATE SET
         device_label = excluded.device_label,
         platform = excluded.platform,
         issued_at = excluded.issued_at,
         expires_at = excluded.expires_at,
         license_payload = excluded.license_payload,
         license_sig = excluded.license_sig,
         status = 'active',
         updated_at = excluded.updated_at`
    ).bind(hwId, operator.id, label, plat, now, expiresAt, payload, sig, now),
    env.DB.prepare(
      'INSERT INTO credit_ledger (operator_id, delta, balance_after, reason, ref_hw_id, created_at) VALUES (?, -1, ?, ?, ?, ?)'
    ).bind(operator.id, creditsLeft, reason, hwId, now),
  ]);

  return json(req, env, {
    ok: true,
    renewed: Boolean(existing),
    already_active: false,
    hw_id: hwId,
    operator_name: operator.name,
    issued_at: now,
    expires_at: expiresAt,
    credits_left: creditsLeft,
    license_payload: payload,
    license_sig: sig,
    offline_token: packOfflineToken(payload, sig),
  });
}

export default {
  async fetch(req, env) {
    if (req.method === 'OPTIONS') return json(req, env, { ok: true });

    const url = new URL(req.url);
    const p = url.pathname;
    const superEmail = String(env.SUPER_ADMIN_EMAIL || 'gabrieljohnrg01@gmail.com').trim().toLowerCase();

    if (p === '/' || p === '/index.html') {
      return new Response(CONSOLE_HTML, {
        headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' },
      });
    }

    if (p === '/api/health') {
      return json(req, env, {
        ok: true,
        service: 'open-pisowifi-license',
        plan: 'yearly',
        days_per_credit: Number(env.LICENSE_DAYS || 365),
        price_php: Number(env.CREDIT_PRICE_PHP || 100),
      });
    }

    // --- Session Check & Logout ---
    if (p === '/api/auth/session' && req.method === 'GET') {
      const s = await getSession(req, env);
      if (!s) return json(req, env, { authenticated: false });
      return json(req, env, { authenticated: true, role: s.role, email: s.email });
    }

    if (p === '/api/auth/logout' && req.method === 'POST') {
      const sid = getCookie(req, 'opw_session');
      if (sid) await env.DB.prepare('DELETE FROM sessions WHERE id = ?').bind(sid).run();
      return json(req, env, { ok: true }, 200, { 'Set-Cookie': sessionCookieHeader('', 0) });
    }

    // --- Register (Step 1: create unverified account & email 6-digit OTP) ---
    if (p === '/api/auth/register' && req.method === 'POST') {
      const body = await readJson(req);
      const name = String(body.name || '').trim().slice(0, 64);
      const email = String(body.email || '').trim().toLowerCase().slice(0, 96);
      const password = String(body.password || '');
      if (!name || !email || !email.includes('@')) return json(req, env, { error: 'Valid name and email are required' }, 400);
      if (email === superEmail) return json(req, env, { error: 'This email is reserved for Super-Admin' }, 409);
      if (password.length < 6) return json(req, env, { error: 'Password must be at least 6 characters' }, 400);

      const existing = await env.DB.prepare('SELECT id, email_verified FROM operators WHERE email = ?').bind(email).first();
      const pwHash = await hashPassword(password);
      const now = nowSec();
      if (existing) {
        if (existing.email_verified) return json(req, env, { error: 'An account with that email already exists' }, 409);
        await env.DB.prepare('UPDATE operators SET name = ?, password_hash = ? WHERE id = ?').bind(name, pwHash, existing.id).run();
      } else {
        const id = `op_${randomHex(6)}`;
        const apiKey = `opk_${randomHex(16)}`;
        await env.DB.prepare(
          'INSERT INTO operators (id, name, email, password_hash, api_key, credits, active, email_verified, created_at) VALUES (?, ?, ?, ?, ?, 0, 1, 0, ?)'
        ).bind(id, name, email, pwHash, apiKey, now).run();
      }

      const sent = await issueOtp(env, { email, name, purpose: 'register' });
      if (!sent.ok) return json(req, env, { error: sent.error }, 503);
      return json(req, env, { ok: true, otp_required: true, purpose: 'register', email });
    }

    // --- Unified Login (Step 1: verify password for Super-Admin OR Operator, email 6-digit OTP) ---
    if (p === '/api/auth/login' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      if (!email || !password) return json(req, env, { error: 'Email and password are required' }, 400);

      if (email === superEmail && env.SUPER_ADMIN_KEY && password === env.SUPER_ADMIN_KEY) {
        const sent = await issueOtp(env, { email, name: 'Super-Admin', purpose: 'login' });
        if (!sent.ok) return json(req, env, { error: sent.error }, 503);
        return json(req, env, { ok: true, otp_required: true, purpose: 'login', email });
      }

      const op = await env.DB.prepare('SELECT * FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (!op || !(await verifyPassword(password, op.password_hash))) {
        return json(req, env, { error: 'Invalid email or password' }, 401);
      }

      const purpose = op.email_verified ? 'login' : 'register';
      const sent = await issueOtp(env, { email, name: op.name, purpose });
      if (!sent.ok) return json(req, env, { error: sent.error }, 503);
      return json(req, env, { ok: true, otp_required: true, purpose, email });
    }

    // --- Verify 6-Digit OTP (Step 2: sets HttpOnly session cookie) ---
    if (p === '/api/auth/verify-otp' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      const purpose = String(body.purpose || 'login').trim();
      const code = String(body.code || '').trim();
      if (!email || !code) return json(req, env, { error: 'Email and 6-digit code are required' }, 400);

      const chk = await checkOtp(env, { email, purpose, code });
      if (!chk.ok) return json(req, env, { error: chk.error }, 401);

      if (email === superEmail) {
        const sid = await createSession(env, { role: 'super', email });
        return json(req, env, { ok: true, role: 'super', email }, 200, {
          'Set-Cookie': sessionCookieHeader(sid),
        });
      }

      const op = await env.DB.prepare('SELECT * FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (!op) return json(req, env, { error: 'Account not found' }, 404);
      if (!op.email_verified) {
        await env.DB.prepare('UPDATE operators SET email_verified = 1 WHERE id = ?').bind(op.id).run();
      }
      const sid = await createSession(env, { role: 'operator', operatorId: op.id, email });
      return json(req, env, { ok: true, role: 'operator', email }, 200, {
        'Set-Cookie': sessionCookieHeader(sid),
      });
    }

    // --- Forgot Password (Step 1: send 6-digit reset OTP) ---
    if (p === '/api/auth/forgot-password' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      if (!email || !email.includes('@')) return json(req, env, { error: 'Enter a valid email address' }, 400);
      if (email === superEmail) {
        return json(req, env, { error: 'Super-Admin password is managed via Wrangler secret SUPER_ADMIN_KEY' }, 400);
      }
      const op = await env.DB.prepare('SELECT id, name, email FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (op) {
        const sent = await issueOtp(env, { email: op.email, name: op.name, purpose: 'reset' });
        if (!sent.ok) return json(req, env, { error: sent.error }, 503);
      }
      // Generic success message so account existence isn't leaked
      return json(req, env, { ok: true, message: 'If that email is registered, a 6-digit reset code has been sent.' });
    }

    // --- Forgot Password (Step 2: verify OTP & set new password) ---
    if (p === '/api/auth/reset-password' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      const code = String(body.code || '').trim();
      const newPass = String(body.new_password || '');
      if (!email || !code || newPass.length < 6) {
        return json(req, env, { error: 'Email, 6-digit code, and new password (min 6 chars) are required' }, 400);
      }
      const chk = await checkOtp(env, { email, purpose: 'reset', code });
      if (!chk.ok) return json(req, env, { error: chk.error }, 401);

      const op = await env.DB.prepare('SELECT id FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (!op) return json(req, env, { error: 'Account not found' }, 404);
      const pwHash = await hashPassword(newPass);
      await env.DB.batch([
        env.DB.prepare('UPDATE operators SET password_hash = ?, email_verified = 1 WHERE id = ?').bind(pwHash, op.id),
        env.DB.prepare('DELETE FROM sessions WHERE operator_id = ?').bind(op.id),
      ]);
      return json(req, env, { ok: true, message: 'Password updated! You can now sign in with your new password.' });
    }

    // --- Device Activation via Yearly License Key (opw-XXXXXXXXXXX) ---
    if (p === '/api/v1/activate-key' && req.method === 'POST') {
      const body = await readJson(req);
      const keyCode = String(body.license_key || '').trim();
      const hwId = normHwid(body.hw_id);
      const plat = String(body.platform || '').slice(0, 32);
      if (!/^opw-[A-Za-z0-9!@#$%^&*+=_-]{11}$/.test(keyCode)) {
        return json(req, env, { error: 'Invalid license key format (expected opw- followed by 11 characters)' }, 400);
      }
      if (!HWID_RE.test(hwId)) {
        return json(req, env, { error: 'Invalid device Hardware ID' }, 400);
      }
      if (!env.LICENSE_PRIVATE_KEY) {
        return json(req, env, { error: 'Server signing key not configured' }, 500);
      }

      const kRow = await env.DB.prepare('SELECT * FROM license_keys WHERE key_code = ?').bind(keyCode).first();
      if (!kRow) return json(req, env, { error: 'License key not found' }, 404);

      const op = await env.DB.prepare('SELECT * FROM operators WHERE id = ? AND active = 1').bind(kRow.operator_id).first();
      if (!op) return json(req, env, { error: 'Operator account disabled' }, 403);

      const now = nowSec();
      const days = Math.max(1, Number(env.LICENSE_DAYS || 365));
      const durationSec = days * 86400;

      // Key already bound to another device
      if (kRow.status === 'active' && kRow.hw_id && kRow.hw_id !== hwId) {
        return json(req, env, { error: 'This license key is bound to another device — unbind it in open-pisowifi.pages.dev/portal first to transfer' }, 409);
      }

      // Same device re-entering its key: return the current (possibly renewed) license
      if (kRow.status === 'active' && kRow.hw_id === hwId && Number(kRow.expires_at) > 0) {
        const existingLic = await env.DB.prepare('SELECT * FROM licenses WHERE hw_id = ?').bind(hwId).first();
        if (existingLic && existingLic.expires_at > now) {
          return json(req, env, {
            ok: true,
            already_active: true,
            hw_id: hwId,
            operator_name: op.name,
            expires_at: existingLic.expires_at,
            offline_token: packOfflineToken(existingLic.license_payload, existingLic.license_sig),
          });
        }
        return json(req, env, { error: 'This license key has expired — renew it on open-pisowifi.pages.dev/portal (Renew +1 Year) then enter it again' }, 402);
      }

      try {
        // Unused key, unbound transfer key (preserves remaining expires_at), or half-activated retry
        const isTransfer = kRow.status === 'unbound';
        if (isTransfer && Number(kRow.expires_at || 0) <= now) {
          return json(req, env, { error: 'This unbound license key has expired — renew it on open-pisowifi.pages.dev/portal first' }, 402);
        }

        const existingDev = await env.DB.prepare('SELECT * FROM licenses WHERE hw_id = ?').bind(hwId).first();
        let expiresAt;
        if (isTransfer) {
          // Preserve remaining time from the transferred key (no free time reset)
          const remaining = Number(kRow.expires_at) - now;
          const baseStart = (existingDev && existingDev.expires_at > now) ? existingDev.expires_at : now;
          expiresAt = baseStart + remaining;
        } else {
          const baseStart = (existingDev && existingDev.expires_at > now) ? existingDev.expires_at : now;
          expiresAt = baseStart + durationSec;
        }

        const payload = buildLicensePayload({
          hwId,
          operatorName: op.name,
          issuedAt: now,
          expiresAt,
          issuer: env.ISSUER || 'OpenPisoWiFi',
        });
        // Sign BEFORE claiming the key so a signing failure never burns a key
        const sig = await signForUsign(payload, env.LICENSE_PRIVATE_KEY);

        const claim = await env.DB.prepare(
          `UPDATE license_keys SET status = 'active', hw_id = ?, activated_at = ?, expires_at = ?
           WHERE key_code = ? AND (status IN ('unused', 'unbound') OR (status = 'active' AND hw_id = ? AND expires_at = 0))`
        ).bind(hwId, now, expiresAt, keyCode, hwId).run();
        if (!claim.meta || claim.meta.changes < 1) {
          return json(req, env, { error: 'This license key is already bound to another device' }, 409);
        }

        try {
          await env.DB.prepare(
            `INSERT INTO licenses (hw_id, operator_id, device_label, platform, issued_at, expires_at, license_payload, license_sig, status, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'active', ?)
             ON CONFLICT(hw_id) DO UPDATE SET
               operator_id = excluded.operator_id,
               device_label = excluded.device_label,
               platform = CASE WHEN excluded.platform != '' THEN excluded.platform ELSE licenses.platform END,
               issued_at = excluded.issued_at,
               expires_at = excluded.expires_at,
               license_payload = excluded.license_payload,
               license_sig = excluded.license_sig,
               status = 'active',
               updated_at = excluded.updated_at`
          ).bind(hwId, op.id, keyCode, plat, now, expiresAt, payload, sig, now).run();
        } catch (dbErr) {
          await env.DB.prepare(
            isTransfer
              ? "UPDATE license_keys SET status = 'unbound', hw_id = '' WHERE key_code = ?"
              : "UPDATE license_keys SET status = 'unused', hw_id = '', activated_at = 0, expires_at = 0 WHERE key_code = ?"
          ).bind(keyCode).run();
          throw dbErr;
        }

        return json(req, env, {
          ok: true,
          transferred: isTransfer,
          hw_id: hwId,
          operator_name: op.name,
          expires_at: expiresAt,
          offline_token: packOfflineToken(payload, sig),
        });
      } catch (e) {
        return json(req, env, { error: 'Activation failed on server: ' + String(e && e.message ? e.message : e).slice(0, 140) }, 500);
      }
    }

    // --- Device Cloud Account Link API (router /admin Account Settings) ---
    if (p === '/api/v1/device-link' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      const hwId = normHwid(body.hw_id);
      if (!email || !password) return json(req, env, { error: 'Cloud email and password are required' }, 400);

      const op = await env.DB.prepare('SELECT * FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (!op || !(await verifyPassword(password, op.password_hash))) {
        return json(req, env, { error: 'Invalid cloud email or password' }, 401);
      }
      if (!op.email_verified) {
        return json(req, env, { error: 'Please verify your email on open-pisowifi.pages.dev first' }, 403);
      }

      let existingToken = '';
      if (HWID_RE.test(hwId)) {
        const lic = await env.DB.prepare('SELECT * FROM licenses WHERE hw_id = ?').bind(hwId).first();
        if (lic && lic.operator_id === op.id && lic.status === 'active' && lic.expires_at > nowSec()) {
          existingToken = packOfflineToken(lic.license_payload, lic.license_sig);
        } else if (!lic) {
          const now = nowSec();
          const plat = String(body.platform || '').slice(0, 32);
          await env.DB.prepare(
            `INSERT INTO licenses (hw_id, operator_id, device_label, platform, issued_at, expires_at, license_payload, license_sig, status, updated_at)
             VALUES (?, ?, '', ?, 0, 0, '', '', 'unactivated', ?)`
          ).bind(hwId, op.id, plat, now).run();
        }
      }
      return json(req, env, {
        ok: true,
        email: op.email,
        operator_name: op.name,
        api_key: op.api_key,
        credits: op.credits,
        existing_offline_token: existingToken,
      });
    }

    // --- Device Online Activation API (router / Orange Pi calls with api_key) ---
    if (p === '/api/v1/activate' && req.method === 'POST') {
      const body = await readJson(req);
      const apiKey = String(body.api_key || getBearer(req) || '').trim();
      if (!apiKey) return json(req, env, { error: 'Operator API key required' }, 401);
      const op = await env.DB.prepare('SELECT * FROM operators WHERE api_key = ? AND active = 1').bind(apiKey).first();
      if (!op) return json(req, env, { error: 'Invalid or disabled operator API key' }, 401);
      return activateOrRenew(req, env, op, {
        hwId: normHwid(body.hw_id),
        deviceLabel: body.device_label,
        platform: body.platform,
        renew: Boolean(body.renew),
      });
    }

    // --- Operator Portal API (Cookie session or Bearer API key) ---
    if (p.startsWith('/api/operator/')) {
      const op = await resolveOperator(req, env);
      if (!op) return json(req, env, { error: 'Session expired — please sign in again' }, 401);

      if (p === '/api/operator/me' && req.method === 'GET') {
        const licRows = await env.DB.prepare(
          'SELECT hw_id, device_label, platform, issued_at, expires_at, status, license_payload, license_sig FROM licenses WHERE operator_id = ? ORDER BY expires_at DESC'
        ).bind(op.id).all();
        const ledgerRows = await env.DB.prepare(
          'SELECT delta, balance_after, reason, ref_hw_id, created_at FROM credit_ledger WHERE operator_id = ? ORDER BY id DESC LIMIT 30'
        ).bind(op.id).all();
        const orderRows = await env.DB.prepare(
          'SELECT id, credits, amount_php, payment_method, reference_no, note, status, created_at, reviewed_at FROM credit_orders WHERE operator_id = ? ORDER BY created_at DESC LIMIT 20'
        ).bind(op.id).all();
        const keyRows = await env.DB.prepare(
          'SELECT key_code, hw_id, status, created_at, activated_at, expires_at FROM license_keys WHERE operator_id = ? ORDER BY CASE WHEN status = \'unused\' THEN 0 ELSE 1 END, created_at DESC LIMIT 200'
        ).bind(op.id).all();
        const licenses = (licRows.results || []).map((r) => ({
          hw_id: r.hw_id,
          device_label: r.device_label,
          platform: r.platform,
          issued_at: r.issued_at,
          expires_at: r.expires_at,
          status: r.status,
          offline_token: packOfflineToken(r.license_payload, r.license_sig),
        }));
        return json(req, env, {
          ok: true,
          price_php: Number(env.CREDIT_PRICE_PHP || 100),
          operator: { id: op.id, name: op.name, email: op.email, credits: op.credits, api_key: op.api_key },
          keys: keyRows.results || [],
          licenses,
          ledger: ledgerRows.results || [],
          orders: orderRows.results || [],
        });
      }

      if (p === '/api/operator/orders' && req.method === 'POST') {
        const body = await readJson(req);
        const credits = Math.floor(Number(body.credits || 0));
        const renewKey = String(body.renew_key || '').trim();
        const method = String(body.payment_method || 'GCash').trim().slice(0, 32);
        const refNo = String(body.reference_no || '').trim().slice(0, 64);
        const note = String(body.note || '').trim().slice(0, 120);
        if (renewKey) {
          const own = await env.DB.prepare('SELECT key_code, hw_id FROM license_keys WHERE key_code = ? AND operator_id = ?').bind(renewKey, op.id).first();
          if (!own) return json(req, env, { error: 'That license key does not belong to your account' }, 404);
          if (!own.hw_id) return json(req, env, { error: 'Activate this key on a device first, then renew it' }, 400);
        }
        const qty = renewKey ? 1 : credits;
        if (qty < 1 || qty > 500) return json(req, env, { error: 'Keys must be between 1 and 500' }, 400);
        if (refNo.length < 4) return json(req, env, { error: 'Payment reference number is required' }, 400);
        const unitPhp = Number(env.CREDIT_PRICE_PHP || 100);
        const amountPhp = qty * unitPhp;
        const id = `ord_${randomHex(6)}`;
        const now = nowSec();
        await env.DB.prepare(
          'INSERT INTO credit_orders (id, operator_id, credits, amount_php, payment_method, reference_no, note, status, created_at, renew_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)'
        ).bind(id, op.id, qty, amountPhp, method, refNo, note, 'pending', now, renewKey).run();
        return json(req, env, { ok: true, order: { id, credits: qty, amount_php: amountPhp, payment_method: method, reference_no: refNo, status: 'pending', renew_key: renewKey } }, 201);
      }

      if (p === '/api/operator/keys/unbind' && req.method === 'POST') {
        const body = await readJson(req);
        const keyCode = String(body.key_code || '').trim();
        if (!keyCode) return json(req, env, { error: 'key_code is required' }, 400);
        const kRow = await env.DB.prepare(
          'SELECT * FROM license_keys WHERE key_code = ? AND operator_id = ?'
        ).bind(keyCode, op.id).first();
        if (!kRow) return json(req, env, { error: 'License key not found in your account' }, 404);
        if (!kRow.hw_id) return json(req, env, { error: 'This key is not currently bound to any device' }, 400);
        const oldHwId = kRow.hw_id;
        await env.DB.batch([
          env.DB.prepare("UPDATE license_keys SET status = 'unbound', hw_id = '' WHERE key_code = ? AND operator_id = ?").bind(keyCode, op.id),
          env.DB.prepare('DELETE FROM licenses WHERE hw_id = ? AND operator_id = ?').bind(oldHwId, op.id),
        ]);
        return json(req, env, { ok: true, key_code: keyCode, unbound_from: oldHwId, expires_at: kRow.expires_at });
      }

      if (p === '/api/operator/activate' && req.method === 'POST') {
        const body = await readJson(req);
        return activateOrRenew(req, env, op, {
          hwId: normHwid(body.hw_id),
          deviceLabel: body.device_label,
          platform: body.platform,
          renew: Boolean(body.renew),
        });
      }
      return json(req, env, { error: 'Unknown operator endpoint' }, 404);
    }

    // --- Super-Admin API (Cookie session or Bearer SUPER_ADMIN_KEY) ---
    if (p.startsWith('/api/super/')) {
      if (!(await isSuperAdmin(req, env))) {
        return json(req, env, { error: 'Super-Admin authentication required' }, 401);
      }

      if (p === '/api/super/operators' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT o.id, o.name, o.email, o.api_key, o.credits, o.active, o.email_verified, o.created_at,
                  (SELECT COUNT(*) FROM licenses l WHERE l.operator_id = o.id) AS device_count,
                  (SELECT COUNT(*) FROM license_keys k WHERE k.operator_id = o.id AND k.status = 'unused') AS unused_keys
           FROM operators o ORDER BY o.created_at DESC`
        ).all();
        return json(req, env, { ok: true, operators: rows.results || [] });
      }

      if (p === '/api/super/operators/delete' && req.method === 'POST') {
        const body = await readJson(req);
        const opId = String(body.operator_id || '').trim();
        if (!opId) return json(req, env, { error: 'operator_id required' }, 400);
        const op = await env.DB.prepare('SELECT id, email FROM operators WHERE id = ?').bind(opId).first();
        if (!op) return json(req, env, { error: 'Operator not found' }, 404);
        await env.DB.batch([
          env.DB.prepare('DELETE FROM sessions WHERE operator_id = ?').bind(opId),
          env.DB.prepare('DELETE FROM verification_codes WHERE email = ?').bind(op.email),
          env.DB.prepare('DELETE FROM credit_orders WHERE operator_id = ?').bind(opId),
          env.DB.prepare('DELETE FROM credit_ledger WHERE operator_id = ?').bind(opId),
          env.DB.prepare('DELETE FROM license_keys WHERE operator_id = ?').bind(opId),
          env.DB.prepare('DELETE FROM licenses WHERE operator_id = ?').bind(opId),
          env.DB.prepare('DELETE FROM operators WHERE id = ?').bind(opId),
        ]);
        return json(req, env, { ok: true, deleted: opId });
      }

      if (p === '/api/super/keys/renew' && req.method === 'POST') {
        const body = await readJson(req);
        const keyCode = String(body.key_code || '').trim();
        if (!keyCode) return json(req, env, { error: 'key_code required' }, 400);
        const rn = await renewKeyOneYear(env, keyCode);
        if (!rn.ok) return json(req, env, { error: rn.error }, 400);
        return json(req, env, { ok: true, key_code: keyCode, expires_at: rn.expires_at });
      }

      if (p === '/api/super/keys/issue' && req.method === 'POST') {
        const body = await readJson(req);
        const opId = String(body.operator_id || '').trim();
        const count = Math.floor(Number(body.count || 1));
        if (!opId || count < 1 || count > 100) return json(req, env, { error: 'operator_id and count (1..100) required' }, 400);
        const op = await env.DB.prepare('SELECT id FROM operators WHERE id = ?').bind(opId).first();
        if (!op) return json(req, env, { error: 'Operator not found' }, 404);
        const keys = await mintKeys(env, opId, count);
        return json(req, env, { ok: true, issued: keys.length, keys });
      }

      if (p === '/api/super/credits' && req.method === 'POST') {
        const body = await readJson(req);
        const opId = String(body.operator_id || '').trim();
        const delta = Math.trunc(Number(body.delta || 0));
        const reason = String(body.reason || (delta >= 0 ? 'Credit top-up' : 'Credit adjustment')).trim().slice(0, 100);
        if (!opId || !delta) return json(req, env, { error: 'operator_id and non-zero delta required' }, 400);

        const res = await env.DB.prepare(
          'UPDATE operators SET credits = credits + ? WHERE id = ? AND credits + ? >= 0'
        ).bind(delta, opId, delta).run();
        if (!res.meta || res.meta.changes < 1) {
          return json(req, env, { error: 'Operator not found or insufficient balance for deduction' }, 400);
        }
        const op = await env.DB.prepare('SELECT credits FROM operators WHERE id = ?').bind(opId).first();
        await env.DB.prepare(
          'INSERT INTO credit_ledger (operator_id, delta, balance_after, reason, created_at) VALUES (?, ?, ?, ?, ?)'
        ).bind(opId, delta, op.credits, reason, nowSec()).run();
        return json(req, env, { ok: true, operator_id: opId, credits: op.credits });
      }

      if (p === '/api/super/orders' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT c.id, c.operator_id, o.name AS operator_name, o.email AS operator_email,
                  c.credits, c.amount_php, c.payment_method, c.reference_no, c.note, c.status, c.created_at, c.renew_key
           FROM credit_orders c JOIN operators o ON o.id = c.operator_id
           ORDER BY CASE WHEN c.status = 'pending' THEN 0 ELSE 1 END, c.created_at DESC LIMIT 100`
        ).all();
        return json(req, env, { ok: true, orders: rows.results || [] });
      }

      if (p === '/api/super/orders/review' && req.method === 'POST') {
        const body = await readJson(req);
        const orderId = String(body.order_id || '').trim();
        const decision = String(body.action || '').trim();
        if (!orderId || (decision !== 'approve' && decision !== 'reject')) {
          return json(req, env, { error: 'order_id and action (approve|reject) required' }, 400);
        }
        const ord = await env.DB.prepare('SELECT * FROM credit_orders WHERE id = ?').bind(orderId).first();
        if (!ord) return json(req, env, { error: 'Order not found' }, 404);
        if (ord.status !== 'pending') return json(req, env, { error: 'Order has already been reviewed' }, 409);
        const now = nowSec();
        if (decision === 'reject') {
          await env.DB.prepare('UPDATE credit_orders SET status = ?, reviewed_at = ? WHERE id = ? AND status = ?')
            .bind('rejected', now, orderId, 'pending').run();
          return json(req, env, { ok: true, status: 'rejected' });
        }
        const mark = await env.DB.prepare('UPDATE credit_orders SET status = ?, reviewed_at = ? WHERE id = ? AND status = ?')
          .bind('approved', now, orderId, 'pending').run();
        if (!mark.meta || mark.meta.changes < 1) return json(req, env, { error: 'Order already reviewed' }, 409);
        if (ord.renew_key) {
          const rn = await renewKeyOneYear(env, ord.renew_key);
          if (!rn.ok) {
            await env.DB.prepare("UPDATE credit_orders SET status = 'pending', reviewed_at = 0 WHERE id = ?").bind(orderId).run();
            return json(req, env, { error: rn.error }, 400);
          }
          return json(req, env, { ok: true, status: 'approved', renewed_key: ord.renew_key, expires_at: rn.expires_at });
        }
        const keys = await mintKeys(env, ord.operator_id, ord.credits);
        return json(req, env, { ok: true, status: 'approved', issued_keys: keys.length, keys });
      }

      if (p === '/api/super/licenses' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT l.hw_id, l.device_label, l.platform, l.issued_at, l.expires_at, l.status, o.name AS operator_name
           FROM licenses l JOIN operators o ON o.id = l.operator_id
           ORDER BY l.updated_at DESC LIMIT 200`
        ).all();
        return json(req, env, { ok: true, licenses: rows.results || [] });
      }

      return json(req, env, { error: 'Unknown super-admin endpoint' }, 404);
    }

    return json(req, env, { error: 'Not found' }, 404);
  },
};
