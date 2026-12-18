/**
 * OpenPisoWiFi Operator Credits & Yearly Licensing Server (Cloudflare Workers + D1)
 * 1 Credit = 1 Year (365 days) per Hardware ID (HWID), renewable (+365 days).
 */

import { buildLicensePayload, signForUsign, packOfflineToken, hashPassword, verifyPassword } from './crypto.js';
import { CONSOLE_HTML } from './ui.js';

const HWID_RE = /^OPW-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$/;

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Authorization, Content-Type',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    },
  });
}

function nowSec() {
  return Math.floor(Date.now() / 1000);
}

function randomHex(bytesLen) {
  const buf = new Uint8Array(bytesLen);
  crypto.getRandomValues(buf);
  return [...buf].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function getBearer(req) {
  const h = req.headers.get('Authorization') || '';
  return h.startsWith('Bearer ') ? h.slice(7).trim() : '';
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

async function activateOrRenew(env, operator, { hwId, deviceLabel = '', platform = '', renew = false }) {
  if (!HWID_RE.test(hwId)) {
    return json({ error: 'Invalid Hardware ID format (expected OPW-XXXX-XXXX-XXXX)' }, 400);
  }
  if (!env.LICENSE_PRIVATE_KEY) {
    return json({ error: 'Server signing key not configured' }, 500);
  }

  const now = nowSec();
  const days = Math.max(1, Number(env.LICENSE_DAYS || 365));
  const durationSec = days * 86400;

  const existing = await env.DB.prepare(
    'SELECT * FROM licenses WHERE hw_id = ?'
  ).bind(hwId).first();

  if (existing && existing.operator_id !== operator.id) {
    return json({ error: 'This Hardware ID is already registered to another operator' }, 409);
  }

  // Idempotent retry guard: if already active and NOT explicitly renewing, return existing license
  if (existing && !renew && existing.status === 'active' && existing.expires_at > now) {
    return json({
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

  // Atomic 1-credit deduction (fails safely if credits < 1)
  const deduct = await env.DB.prepare(
    'UPDATE operators SET credits = credits - 1 WHERE id = ? AND active = 1 AND credits >= 1'
  ).bind(operator.id).run();

  if (!deduct.meta || deduct.meta.changes < 1) {
    return json({ error: 'Insufficient credits (1 credit required for 1-year activation/renewal)' }, 402);
  }

  const updatedOp = await env.DB.prepare('SELECT credits FROM operators WHERE id = ?')
    .bind(operator.id).first();
  const creditsLeft = updatedOp ? updatedOp.credits : 0;

  // Stack remaining days on early renewal; otherwise start from now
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

  return json({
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
    if (req.method === 'OPTIONS') return json({ ok: true });

    const url = new URL(req.url);
    const p = url.pathname;

    if (p === '/' || p === '/index.html') {
      return new Response(CONSOLE_HTML, {
        headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' },
      });
    }

    if (p === '/api/health') {
      return json({
        ok: true,
        service: 'open-pisowifi-license',
        plan: 'yearly',
        days_per_credit: Number(env.LICENSE_DAYS || 365),
        price_php: Number(env.CREDIT_PRICE_PHP || 300),
      });
    }

    // --- Public Operator Auth (Register / Login for open-pisowifi.pages.dev/portal.html) ---
    if (p === '/api/auth/register' && req.method === 'POST') {
      const body = await readJson(req);
      const name = String(body.name || '').trim().slice(0, 64);
      const email = String(body.email || '').trim().toLowerCase().slice(0, 96);
      const password = String(body.password || '');
      if (!name || !email || !email.includes('@')) return json({ error: 'Valid name and email are required' }, 400);
      if (password.length < 6) return json({ error: 'Password must be at least 6 characters' }, 400);
      const id = `op_${randomHex(6)}`;
      const apiKey = `opk_${randomHex(16)}`;
      const pwHash = await hashPassword(password);
      const now = nowSec();
      try {
        await env.DB.prepare(
          'INSERT INTO operators (id, name, email, password_hash, api_key, credits, active, created_at) VALUES (?, ?, ?, ?, ?, 0, 1, ?)'
        ).bind(id, name, email, pwHash, apiKey, now).run();
      } catch {
        return json({ error: 'An account with that email already exists' }, 409);
      }
      return json({ ok: true, api_key: apiKey, operator: { id, name, email, credits: 0 } }, 201);
    }

    if (p === '/api/auth/login' && req.method === 'POST') {
      const body = await readJson(req);
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      if (!email || !password) return json({ error: 'Email and password are required' }, 400);
      const op = await env.DB.prepare('SELECT * FROM operators WHERE email = ? AND active = 1').bind(email).first();
      if (!op || !(await verifyPassword(password, op.password_hash))) {
        return json({ error: 'Invalid email or password' }, 401);
      }
      return json({
        ok: true,
        api_key: op.api_key,
        operator: { id: op.id, name: op.name, email: op.email, credits: op.credits },
      });
    }

    // --- Device Online Activation API ---
    if (p === '/api/v1/activate' && req.method === 'POST') {
      const body = await readJson(req);
      const apiKey = String(body.api_key || getBearer(req) || '').trim();
      if (!apiKey) return json({ error: 'Operator API key required' }, 401);
      const op = await env.DB.prepare('SELECT * FROM operators WHERE api_key = ? AND active = 1')
        .bind(apiKey).first();
      if (!op) return json({ error: 'Invalid or disabled operator API key' }, 401);
      return activateOrRenew(env, op, {
        hwId: normHwid(body.hw_id),
        deviceLabel: body.device_label,
        platform: body.platform,
        renew: Boolean(body.renew),
      });
    }

    // --- Operator Console API ---
    if (p.startsWith('/api/operator/')) {
      const apiKey = getBearer(req);
      const op = apiKey
        ? await env.DB.prepare('SELECT * FROM operators WHERE api_key = ? AND active = 1').bind(apiKey).first()
        : null;
      if (!op) return json({ error: 'Invalid operator API key' }, 401);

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
        const licenses = (licRows.results || []).map((r) => ({
          hw_id: r.hw_id,
          device_label: r.device_label,
          platform: r.platform,
          issued_at: r.issued_at,
          expires_at: r.expires_at,
          status: r.status,
          offline_token: packOfflineToken(r.license_payload, r.license_sig),
        }));
        return json({
          ok: true,
          price_php: Number(env.CREDIT_PRICE_PHP || 300),
          operator: { id: op.id, name: op.name, email: op.email, credits: op.credits, api_key: op.api_key },
          licenses,
          ledger: ledgerRows.results || [],
          orders: orderRows.results || [],
        });
      }

      if (p === '/api/operator/orders' && req.method === 'POST') {
        const body = await readJson(req);
        const credits = Math.floor(Number(body.credits || 0));
        const method = String(body.payment_method || 'GCash').trim().slice(0, 32);
        const refNo = String(body.reference_no || '').trim().slice(0, 64);
        const note = String(body.note || '').trim().slice(0, 120);
        if (credits < 1 || credits > 500) return json({ error: 'Credits must be between 1 and 500' }, 400);
        if (refNo.length < 4) return json({ error: 'Payment reference number is required' }, 400);
        const unitPhp = Number(env.CREDIT_PRICE_PHP || 300);
        const amountPhp = credits * unitPhp;
        const id = `ord_${randomHex(6)}`;
        const now = nowSec();
        await env.DB.prepare(
          'INSERT INTO credit_orders (id, operator_id, credits, amount_php, payment_method, reference_no, note, status, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)'
        ).bind(id, op.id, credits, amountPhp, method, refNo, note, 'pending', now).run();
        return json({ ok: true, order: { id, credits, amount_php: amountPhp, payment_method: method, reference_no: refNo, status: 'pending' } }, 201);
      }

      if (p === '/api/operator/activate' && req.method === 'POST') {
        const body = await readJson(req);
        return activateOrRenew(env, op, {
          hwId: normHwid(body.hw_id),
          deviceLabel: body.device_label,
          platform: body.platform,
          renew: Boolean(body.renew),
        });
      }
      return json({ error: 'Unknown operator endpoint' }, 404);
    }

    // --- Super-Admin API ---
    if (p.startsWith('/api/super/')) {
      const token = getBearer(req);
      if (!env.SUPER_ADMIN_KEY || token !== env.SUPER_ADMIN_KEY) {
        return json({ error: 'Super-Admin authentication required' }, 401);
      }

      if (p === '/api/super/operators' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT o.id, o.name, o.email, o.api_key, o.credits, o.active, o.created_at,
                  (SELECT COUNT(*) FROM licenses l WHERE l.operator_id = o.id) AS device_count
           FROM operators o ORDER BY o.created_at DESC`
        ).all();
        return json({ ok: true, operators: rows.results || [] });
      }

      if (p === '/api/super/operators' && req.method === 'POST') {
        const body = await readJson(req);
        const name = String(body.name || '').trim().slice(0, 64);
        const email = String(body.email || '').trim().toLowerCase().slice(0, 96);
        const credits = Math.max(0, Math.floor(Number(body.credits || 0)));
        if (!name || !email) return json({ error: 'Name and email are required' }, 400);
        const id = `op_${randomHex(6)}`;
        const apiKey = `opk_${randomHex(16)}`;
        const now = nowSec();
        try {
          const stmts = [
            env.DB.prepare(
              'INSERT INTO operators (id, name, email, api_key, credits, active, created_at) VALUES (?, ?, ?, ?, ?, 1, ?)'
            ).bind(id, name, email, apiKey, credits, now),
          ];
          if (credits > 0) {
            stmts.push(
              env.DB.prepare(
                'INSERT INTO credit_ledger (operator_id, delta, balance_after, reason, created_at) VALUES (?, ?, ?, ?, ?)'
              ).bind(id, credits, credits, 'Initial credit grant', now)
            );
          }
          await env.DB.batch(stmts);
        } catch (e) {
          return json({ error: 'Operator email already exists' }, 409);
        }
        return json({ ok: true, operator: { id, name, email, api_key: apiKey, credits } }, 201);
      }

      if (p === '/api/super/credits' && req.method === 'POST') {
        const body = await readJson(req);
        const opId = String(body.operator_id || '').trim();
        const delta = Math.trunc(Number(body.delta || 0));
        const reason = String(body.reason || (delta >= 0 ? 'Credit top-up' : 'Credit adjustment')).trim().slice(0, 100);
        if (!opId || !delta) return json({ error: 'operator_id and non-zero delta required' }, 400);

        const res = await env.DB.prepare(
          'UPDATE operators SET credits = credits + ? WHERE id = ? AND credits + ? >= 0'
        ).bind(delta, opId, delta).run();
        if (!res.meta || res.meta.changes < 1) {
          return json({ error: 'Operator not found or insufficient balance for deduction' }, 400);
        }
        const op = await env.DB.prepare('SELECT credits FROM operators WHERE id = ?').bind(opId).first();
        await env.DB.prepare(
          'INSERT INTO credit_ledger (operator_id, delta, balance_after, reason, created_at) VALUES (?, ?, ?, ?, ?)'
        ).bind(opId, delta, op.credits, reason, nowSec()).run();
        return json({ ok: true, operator_id: opId, credits: op.credits });
      }

      if (p === '/api/super/orders' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT c.id, c.operator_id, o.name AS operator_name, o.email AS operator_email,
                  c.credits, c.amount_php, c.payment_method, c.reference_no, c.note, c.status, c.created_at
           FROM credit_orders c JOIN operators o ON o.id = c.operator_id
           ORDER BY CASE WHEN c.status = 'pending' THEN 0 ELSE 1 END, c.created_at DESC LIMIT 100`
        ).all();
        return json({ ok: true, orders: rows.results || [] });
      }

      if (p === '/api/super/orders/review' && req.method === 'POST') {
        const body = await readJson(req);
        const orderId = String(body.order_id || '').trim();
        const decision = String(body.action || '').trim();
        if (!orderId || (decision !== 'approve' && decision !== 'reject')) {
          return json({ error: 'order_id and action (approve|reject) required' }, 400);
        }
        const ord = await env.DB.prepare('SELECT * FROM credit_orders WHERE id = ?').bind(orderId).first();
        if (!ord) return json({ error: 'Order not found' }, 404);
        if (ord.status !== 'pending') return json({ error: 'Order has already been reviewed' }, 409);
        const now = nowSec();
        if (decision === 'reject') {
          await env.DB.prepare('UPDATE credit_orders SET status = ?, reviewed_at = ? WHERE id = ? AND status = ?')
            .bind('rejected', now, orderId, 'pending').run();
          return json({ ok: true, status: 'rejected' });
        }
        const mark = await env.DB.prepare('UPDATE credit_orders SET status = ?, reviewed_at = ? WHERE id = ? AND status = ?')
          .bind('approved', now, orderId, 'pending').run();
        if (!mark.meta || mark.meta.changes < 1) return json({ error: 'Order already reviewed' }, 409);
        await env.DB.prepare('UPDATE operators SET credits = credits + ? WHERE id = ?')
          .bind(ord.credits, ord.operator_id).run();
        const opRow = await env.DB.prepare('SELECT credits FROM operators WHERE id = ?').bind(ord.operator_id).first();
        await env.DB.prepare(
          'INSERT INTO credit_ledger (operator_id, delta, balance_after, reason, created_at) VALUES (?, ?, ?, ?, ?)'
        ).bind(ord.operator_id, ord.credits, opRow.credits, `Approved order ${orderId} (${ord.payment_method} ${ord.reference_no})`, now).run();
        return json({ ok: true, status: 'approved', credits: opRow.credits });
      }

      if (p === '/api/super/licenses' && req.method === 'GET') {
        const rows = await env.DB.prepare(
          `SELECT l.hw_id, l.device_label, l.platform, l.issued_at, l.expires_at, l.status, o.name AS operator_name
           FROM licenses l JOIN operators o ON o.id = l.operator_id
           ORDER BY l.updated_at DESC LIMIT 200`
        ).all();
        return json({ ok: true, licenses: rows.results || [] });
      }

      return json({ error: 'Unknown super-admin endpoint' }, 404);
    }

    return json({ error: 'Not found' }, 404);
  },
};
