export const CONSOLE_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>OpenPisoWiFi Credits &amp; Licensing Console</title>
  <style>
    :root { --bg:#050a18; --card:rgba(15,23,42,.8); --border:rgba(148,163,184,.18); --text:#f1f5f9; --muted:#94a3b8; --cyan:#38bdf8; --green:#10b981; --amber:#f59e0b; --red:#ef4444; }
    * { box-sizing:border-box; }
    body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; color:var(--text); background:radial-gradient(800px 420px at 15% -10%,rgba(14,165,233,.2),transparent 60%),var(--bg); min-height:100vh; padding:20px; }
    .wrap { max-width:960px; margin:0 auto; }
    h1 { margin:0 0 4px; font-size:1.5rem; }
    .sub { margin:0 0 18px; color:var(--muted); font-size:.9rem; }
    .tabs { display:flex; gap:8px; margin-bottom:16px; }
    .tab { padding:9px 16px; border-radius:10px; border:1px solid var(--border); background:var(--card); color:var(--muted); cursor:pointer; font-weight:700; }
    .tab.active { color:#fff; border-color:var(--cyan); background:rgba(14,165,233,.2); }
    .card { background:var(--card); border:1px solid var(--border); border-radius:16px; padding:18px; margin-bottom:16px; }
    .row { display:flex; flex-wrap:wrap; gap:10px; align-items:center; }
    input { flex:1; min-width:180px; padding:10px 12px; border-radius:10px; border:1px solid var(--border); background:#0b132b; color:var(--text); font-size:.9rem; }
    button { padding:10px 16px; border-radius:10px; border:0; background:linear-gradient(135deg,#0ea5e9,#6366f1); color:#fff; font-weight:700; cursor:pointer; }
    button.sec { background:#1e293b; border:1px solid var(--border); }
    button:disabled { opacity:.5; cursor:not-allowed; }
    .kpi { font-size:1.8rem; font-weight:800; color:var(--cyan); }
    table { width:100%; border-collapse:collapse; margin-top:10px; font-size:.85rem; }
    th,td { text-align:left; padding:9px 8px; border-bottom:1px solid var(--border); }
    th { color:var(--muted); font-weight:600; }
    .badge { padding:3px 9px; border-radius:999px; font-size:.75rem; font-weight:700; }
    .ok { background:rgba(16,185,129,.18); color:#34d399; }
    .exp { background:rgba(239,68,68,.18); color:#f87171; }
    .msg { margin:10px 0 0; font-size:.86rem; color:var(--cyan); word-break:break-all; }
    .err { color:var(--red); }
    .hidden { display:none; }
    code { background:#0b132b; padding:2px 6px; border-radius:6px; color:#7dd3fc; font-size:.82rem; }
  </style>
</head>
<body>
<div class="wrap">
  <h1>OpenPisoWiFi Credits &amp; Licensing</h1>
  <p class="sub">1 Credit = 1 Year (365 Days) per Device Hardware ID &bull; Ed25519 Signed Offline-Capable Licenses</p>

  <div class="tabs">
    <button class="tab active" id="tabOp">Operator Console</button>
    <button class="tab" id="tabSuper">Super-Admin</button>
  </div>

  <div id="viewOp">
    <div class="card">
      <div class="row">
        <input id="opKey" type="password" placeholder="Enter Operator API Key (opk_...)">
        <button id="btnOpLogin">Load Account</button>
      </div>
      <p id="opLoginMsg" class="msg"></p>
    </div>

    <div id="opDash" class="hidden">
      <div class="card">
        <div class="row" style="justify-content:space-between;">
          <div>
            <div style="color:var(--muted);font-size:.82rem;">Operator</div>
            <strong id="opName">-</strong>
          </div>
          <div style="text-align:right;">
            <div style="color:var(--muted);font-size:.82rem;">Available Credits</div>
            <div class="kpi" id="opCredits">0</div>
          </div>
        </div>
      </div>

      <div class="card">
        <h3 style="margin:0 0 10px;">Activate or Renew Device (1 Credit = 1 Year)</h3>
        <div class="row">
          <input id="actHwid" placeholder="Hardware ID (OPW-XXXX-XXXX-XXXX)">
          <input id="actLabel" placeholder="Device Label (e.g. Store 1 Ruijie)">
          <button id="btnAct">Activate (1 Credit)</button>
          <button id="btnRenew" class="sec">Renew +1 Year</button>
        </div>
        <p id="actMsg" class="msg"></p>
      </div>

      <div class="card">
        <h3 style="margin:0 0 6px;">Your Licensed Devices</h3>
        <table>
          <thead><tr><th>Hardware ID</th><th>Label</th><th>Expires</th><th>Status</th><th>Offline Token</th></tr></thead>
          <tbody id="opLicBody"></tbody>
        </table>
      </div>
    </div>
  </div>

  <div id="viewSuper" class="hidden">
    <div class="card">
      <div class="row">
        <input id="superKey" type="password" placeholder="Enter SUPER_ADMIN_KEY">
        <button id="btnSuperLoad">Sign In</button>
      </div>
      <p id="superMsg" class="msg"></p>
    </div>

    <div id="superDash" class="hidden">
      <div class="card">
        <h3 style="margin:0 0 10px;">Create Operator</h3>
        <div class="row">
          <input id="newOpName" placeholder="Operator Name">
          <input id="newOpEmail" placeholder="Email">
          <input id="newOpCredits" type="number" value="5" min="0" style="max-width:120px;">
          <button id="btnCreateOp">Create</button>
        </div>
        <p id="createOpMsg" class="msg"></p>
      </div>

      <div class="card">
        <h3 style="margin:0 0 6px;">Operators &amp; Credits</h3>
        <table>
          <thead><tr><th>Name</th><th>Email</th><th>API Key</th><th>Devices</th><th>Credits</th><th>Top Up</th></tr></thead>
          <tbody id="superOpBody"></tbody>
        </table>
      </div>
    </div>
  </div>
</div>

<script>
const $ = (id) => document.getElementById(id);
const fmtDate = (ts) => new Date(ts * 1000).toISOString().slice(0, 10);

$('tabOp').onclick = () => { $('tabOp').classList.add('active'); $('tabSuper').classList.remove('active'); $('viewOp').classList.remove('hidden'); $('viewSuper').classList.add('hidden'); };
$('tabSuper').onclick = () => { $('tabSuper').classList.add('active'); $('tabOp').classList.remove('active'); $('viewSuper').classList.remove('hidden'); $('viewOp').classList.add('hidden'); };

async function api(path, token, method = 'GET', body) {
  const res = await fetch(path, {
    method,
    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json();
  if (!res.ok) throw new Error(data.error || ('HTTP ' + res.status));
  return data;
}

async function loadOp() {
  const k = $('opKey').value.trim();
  $('opLoginMsg').textContent = '';
  try {
    const d = await api('/api/operator/me', k);
    $('opDash').classList.remove('hidden');
    $('opName').textContent = d.operator.name + ' (' + d.operator.email + ')';
    $('opCredits').textContent = d.operator.credits;
    const now = Math.floor(Date.now() / 1000);
    $('opLicBody').innerHTML = d.licenses.length
      ? d.licenses.map((l) => {
          const alive = l.expires_at > now;
          return '<tr><td><code>' + l.hw_id + '</code></td><td>' + (l.device_label || '-') + '</td><td>' + fmtDate(l.expires_at) + '</td><td><span class="badge ' + (alive ? 'ok' : 'exp') + '">' + (alive ? 'Active' : 'Expired') + '</span></td><td><button class="sec" data-tok="' + l.offline_token + '">Copy Token</button></td></tr>';
        }).join('')
      : '<tr><td colspan="5" style="color:var(--muted);">No activated devices yet.</td></tr>';
  } catch (e) {
    $('opLoginMsg').className = 'msg err';
    $('opLoginMsg').textContent = e.message;
  }
}

$('btnOpLogin').onclick = loadOp;
async function doAct(renew) {
  const k = $('opKey').value.trim();
  $('actMsg').className = 'msg';
  $('actMsg').textContent = 'Processing...';
  try {
    const r = await api('/api/operator/activate', k, 'POST', {
      hw_id: $('actHwid').value.trim(),
      device_label: $('actLabel').value.trim(),
      renew,
    });
    $('actMsg').textContent = 'Success! Expires ' + fmtDate(r.expires_at) + ' | Credits left: ' + r.credits_left + ' | Offline Token copied if allowed.';
    try { await navigator.clipboard.writeText(r.offline_token); } catch (_) {}
    loadOp();
  } catch (e) {
    $('actMsg').className = 'msg err';
    $('actMsg').textContent = e.message;
  }
}
$('btnAct').onclick = () => doAct(false);
$('btnRenew').onclick = () => doAct(true);

async function loadSuper() {
  const k = $('superKey').value.trim();
  $('superMsg').textContent = '';
  try {
    const d = await api('/api/super/operators', k);
    $('superDash').classList.remove('hidden');
    $('superOpBody').innerHTML = d.operators.map((o) =>
      '<tr><td>' + o.name + '</td><td>' + o.email + '</td><td><code>' + o.api_key + '</code></td><td>' + o.device_count + '</td><td><strong>' + o.credits + '</strong></td><td><button class="sec" data-topup="' + o.id + '">+5</button> <button class="sec" data-topup1="' + o.id + '">+1</button></td></tr>'
    ).join('') || '<tr><td colspan="6" style="color:var(--muted);">No operators yet.</td></tr>';
  } catch (e) {
    $('superMsg').className = 'msg err';
    $('superMsg').textContent = e.message;
  }
}
$('btnSuperLoad').onclick = loadSuper;
$('btnCreateOp').onclick = async () => {
  const k = $('superKey').value.trim();
  try {
    const r = await api('/api/super/operators', k, 'POST', {
      name: $('newOpName').value.trim(),
      email: $('newOpEmail').value.trim(),
      credits: Number($('newOpCredits').value || 0),
    });
    $('createOpMsg').className = 'msg';
    $('createOpMsg').textContent = 'Created! API Key: ' + r.operator.api_key;
    loadSuper();
  } catch (e) {
    $('createOpMsg').className = 'msg err';
    $('createOpMsg').textContent = e.message;
  }
};

document.addEventListener('click', async (e) => {
  const tok = e.target.closest('[data-tok]');
  if (tok) {
    await navigator.clipboard.writeText(tok.dataset.tok);
    tok.textContent = 'Copied!';
    setTimeout(() => { tok.textContent = 'Copy Token'; }, 1200);
  }
  const t5 = e.target.closest('[data-topup]');
  const t1 = e.target.closest('[data-topup1]');
  if (t5 || t1) {
    const id = (t5 || t1).dataset.topup || (t5 || t1).dataset.topup1;
    await api('/api/super/credits', $('superKey').value.trim(), 'POST', { operator_id: id, delta: t5 ? 5 : 1 });
    loadSuper();
  }
});
</script>
</body>
</html>`;
