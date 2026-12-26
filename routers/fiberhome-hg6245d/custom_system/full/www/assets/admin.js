(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  let token = sessionStorage.getItem('openwifi_admin') || '';
  let pollTimer = null;
  let currentRates = [];

  const ICON_CLOCK = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>';
  const ICON_BARS = '<svg viewBox="0 0 24 24" fill="currentColor"><rect x="3" y="14" width="4" height="7" rx="1"/><rect x="10" y="9" width="4" height="12" rx="1"/><rect x="17" y="4" width="4" height="17" rx="1"/></svg>';
  const ICON_COPY = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>';
  const ICON_TRASH = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/><path d="M10 11v6M14 11v6"/></svg>';

  async function adminApi(action, method = 'GET', body = null) {
    const opts = { method, headers: { Authorization: `Bearer ${token}` } };
    if (body) {
      opts.headers['Content-Type'] = 'application/json';
      opts.body = JSON.stringify(body);
    }
    const res = await fetch(`/cgi-bin/admin?action=${encodeURIComponent(action)}`, opts);
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Request failed');
    return data;
  }

  function fmtBytes(b) {
    if (!b) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    let i = 0;
    while (b >= 1024 && i < units.length - 1) { b /= 1024; i++; }
    return `${b.toFixed(1)} ${units[i]}`;
  }

  function fmtMin(sec) {
    return `${Math.ceil((sec || 0) / 60)} min`;
  }

  async function loadDashboard() {
    try {
      const d = await adminApi('overview');
      $('rp2725Bandwidth').hidden = d.bandwidth_enforced !== false;
      if ($('rp2725BuildVersion') && d.version) { $('rp2725BuildVersion').textContent = `Build ${d.version}`; $('rp2725BuildVersion').hidden = false; }
      const isAdmin = (d.role || 'admin') === 'admin';
      if ($('fhUpgradeShortcut')) $('fhUpgradeShortcut').classList.toggle('hidden', d.role !== 'admin');
      $('loginCard').classList.add('hidden');
      $('dash').classList.remove('hidden');

      $('roleTitle').textContent = isAdmin ? 'Admin' : 'Operator';
      $('roleBadge').textContent = `${isAdmin ? 'Admin' : 'Operator'} (${d.username || ''})`;
      $('roleBadge').className = isAdmin ? 'badge badge-on' : 'badge badge-pause';
      $('btnLogout').classList.remove('hidden');

      if (d.accounts) {
        if ($('newAdminUser') && !$('newAdminUser').matches(':focus')) $('newAdminUser').value = d.accounts.admin_username || 'admin';
      }
      if (d.gpio) {
        if (!$('gpioChip').matches(':focus')) $('gpioChip').value = d.gpio.chip || 'gpiochip0';
        if (!$('gpioPulse').matches(':focus')) $('gpioPulse').value = d.gpio.pulse_pin ?? 12;
        if (!$('gpioRelay').matches(':focus')) $('gpioRelay').value = d.gpio.relay_pin ?? 11;
        $('chkPowercut').checked = d.gpio.powercut !== false;
        $('chkRelayHigh').checked = d.gpio.relay_active_high !== false;
      }

      document.querySelectorAll('[data-admin-only]').forEach((el) => {
        el.classList.toggle('hidden', !isAdmin);
      });
      const cloud = d.cloud || { linked: false, email: '', name: '' };
      if ($('licEmail') && cloud.linked && !$('licEmail').matches(':focus') && !$('licEmail').value) {
        $('licEmail').value = cloud.email || '';
      }
      if ($('btnActivateOnline')) {
        $('btnActivateOnline').dataset.cloudLinked = cloud.linked ? '1' : '0';
      }

      const lic = d.license || { active: true, expired: false, hw_id: 'OPW-0000-0000-0000', operator: '', expires_at: 0, days_left: 0 };
      const isLicensed = !!lic.active;
      if ($('licenseBanner')) {
        $('licenseBanner').classList.toggle('hidden', isLicensed);
        if (!isLicensed) {
          $('licenseBannerTitle').textContent = lic.expired
            ? 'Read-Only Mode — Yearly License Expired'
            : 'Read-Only Mode — Device License Required';
          $('licenseBannerSub').textContent = isAdmin
            ? 'Enter your yearly License Key (opw-...) below to unlock editing & controls.'
            : 'Ask your Admin to activate or renew this device with a yearly License Key (opw-...).';
        }
      }
      if ($('licBadge')) {
        $('licBadge').className = isLicensed ? 'badge badge-on' : 'badge badge-off';
        $('licBadge').textContent = isLicensed ? `Active (${lic.days_left}d left)` : (lic.expired ? 'Expired' : 'Unlicensed');
      }
      if ($('btnCopyHwid')) {
        $('btnCopyHwid').textContent = lic.hw_id || 'OPW-0000-0000-0000';
        $('btnCopyHwid').dataset.copy = lic.hw_id || '';
      }
      if ($('licExpiryText')) {
        if (isLicensed && lic.expires_at) {
          const dt = new Date(lic.expires_at * 1000).toISOString().slice(0, 10);
          $('licExpiryText').textContent = `Licensed to ${lic.operator || 'Operator'} • Expires ${dt} (${lic.days_left} days left)`;
        } else if (lic.expired && lic.expires_at) {
          const dt = new Date(lic.expires_at * 1000).toISOString().slice(0, 10);
          $('licExpiryText').textContent = `Expired on ${dt} — renew with 1 credit (+365 days)`;
        } else {
          $('licExpiryText').textContent = 'Not activated — Read-Only Mode active';
        }
      }
      if ($('btnActivateOnline')) {
        $('btnActivateOnline').textContent = isLicensed ? 'Renew +1 Year' : 'Activate';
        $('btnActivateOnline').dataset.renew = isLicensed ? '1' : '0';
      }

      // Show Orange Pi GPIO & Check-for-Updates cards only on Orange Pi; show .bin flasher on OpenWrt routers; show stock updater guide on FiberHome
      const platform = d.platform || 'orangepi';
      const isOrangePi = false;
      const isFiberhome = true;
      if ($('gpioCard')) $('gpioCard').classList.toggle('hidden', !isAdmin || !isOrangePi);
      if ($('updateCard')) $('updateCard').classList.toggle('hidden', !isAdmin || !isOrangePi);
      if ($('fwCard')) $('fwCard').classList.toggle('hidden', !isAdmin || isOrangePi || isFiberhome);
      if ($('fhStockCard')) $('fhStockCard').classList.toggle('hidden', d.role !== 'admin');
      if ($('curVersionBadge') && d.version) $('curVersionBadge').textContent = `Build ${d.version}`;

      // Render ESP8266 Coinbox status, live pins & pre-fill USB Web Flasher link
      const GPIO_LABELS = { 0: 'D3', 2: 'D4', 4: 'D2', 5: 'D1', 12: 'D6', 13: 'D7', 14: 'D5', 15: 'D8', 16: 'D0', 255: 'Off' };
      const pinName = (g) => GPIO_LABELS[Number(g)] || `GPIO${g}`;
      if (d.coinbox && $('hdrCbBadge')) {
        $('hdrCbBadge').classList.remove('hidden');
        $('hdrCbBadge').className = d.coinbox.online ? 'badge badge-on' : 'badge badge-off';
        $('hdrCbBadge').textContent = d.coinbox.online
          ? `Coinbox: Online (${(d.coinbox.devices || []).filter((x) => x.online).length})`
          : 'Coinbox: Offline';
      }
      if (d.coinbox && $('coinboxCard')) {
        const cb = d.coinbox;
        if ($('cbStatusBadge')) {
          $('cbStatusBadge').className = cb.online ? 'badge badge-on' : 'badge badge-off';
          $('cbStatusBadge').textContent = cb.online ? 'Coinbox Online' : 'Offline';
        }
        if (cb.pins) {
          if ($('cbPulsePin') && !$('cbPulsePin').matches(':focus')) $('cbPulsePin').value = String(cb.pins.pulse_pin ?? 14);
          if ($('cbRelayPin') && !$('cbRelayPin').matches(':focus')) $('cbRelayPin').value = String(cb.pins.relay_pin ?? 12);
          if ($('cbRelayHigh') && !$('cbRelayHigh').matches(':focus')) $('cbRelayHigh').value = cb.pins.relay_active_high === false ? 'false' : 'true';
        }
        if ($('btnUsbFlashEsp')) {
          const qs = new URLSearchParams();
          if (cb.ssid) qs.set('ssid', cb.ssid);
          if (cb.secret) qs.set('secret', cb.secret);
          $('btnUsbFlashEsp').href = `https://open-pisowifi.pages.dev/flasher${qs.toString() ? '?' + qs.toString() : ''}`;
        }
        if ($('cbOtaBadge')) {
          if (cb.ota_staged) {
            $('cbOtaBadge').className = 'badge badge-on';
            $('cbOtaBadge').textContent = `OTA Staged: ${cb.ota_id || 'ready'} (${Math.round((cb.ota_size || 0) / 1024)} KB)`;
          } else {
            $('cbOtaBadge').className = 'badge badge-off';
            $('cbOtaBadge').textContent = 'No Wi-Fi OTA staged';
          }
        }
        if ($('btnClearCbOta')) $('btnClearCbOta').classList.toggle('hidden', !cb.ota_staged);
        if ($('cbDevicesBody')) {
          const devs = cb.devices || [];
          $('cbDevicesBody').innerHTML = devs.length
            ? devs.map((dev) => `<tr>
                <td><span class="code-chip">${dev.id}</span></td>
                <td>${dev.ip || '-'}</td>
                <td>v${dev.fw || '?'}</td>
                <td>${dev.rssi ? `${dev.rssi} dBm` : '-'}</td>
                <td>${pinName(dev.pulse_pin ?? 14)} / ${pinName(dev.relay_pin ?? 12)} (${dev.relay_active_high === false ? 'LOW' : 'HIGH'})</td>
                <td>${dev.pulses ?? 0}</td>
                <td><span class="badge ${dev.online ? 'badge-on' : 'badge-off'}">${dev.online ? 'Online' : `${dev.age_sec || 0}s ago`}</span></td>
              </tr>`).join('')
            : '<tr><td colspan="7" style="text-align:center;color:#94a3b8;padding:14px;">No ESP8266 coinbox connected yet — click USB Flash New ESP8266 to set one up</td></tr>';
        }
      }

      const earn = d.earnings || d.sales || {};
      $('earn24h').textContent = `PHP ${earn.last_24h_pesos || 0}`;
      $('earnMonth').textContent = `PHP ${earn.monthly_pesos || 0}`;
      $('earnTotal').textContent = `PHP ${earn.total_pesos || 0}`;
      $('txCount').textContent = earn.transactions || 0;

      const active = d.sessions.filter((s) => s.state === 'active').length;
      $('activeCount').textContent = active;
      $('sessionPill').textContent = `${d.sessions.length} Session${d.sessions.length === 1 ? '' : 's'}`;

      $('chkAntiTether').checked = !!d.anti_tether;
      if ($('chkAntiVpn')) $('chkAntiVpn').checked = d.anti_vpn !== false;
      $('chkAdultShield').checked = !!d.adult_shield;

      const sb = $('sessionsBody');
      sb.innerHTML = '';
      if (d.sessions.length === 0) {
        sb.innerHTML = '<tr><td colspan="6" style="text-align:center;color:#94a3b8;padding:18px;">No active or paused sessions</td></tr>';
      } else {
        d.sessions.forEach((s) => {
          const tr = document.createElement('tr');
          const bClass = s.state === 'active' ? 'badge-on' : 'badge-pause';
          const bLabel = s.state === 'active' ? 'Active' : 'Paused';
          const actCell = isAdmin
            ? `<button class="btn btn-danger btn-sm" data-kick="${s.mac}">&times; Kick</button>`
            : '<span style="color:#64748b;font-size:0.78rem;">View only</span>';
          tr.innerHTML = `<td>${s.mac}</td><td>${s.ip || '-'}</td><td><span class="badge ${bClass}" style="padding:3px 10px;font-size:0.76rem">${bLabel}</span></td><td><span class="cell-icon">${ICON_CLOCK}${fmtMin(s.remaining_sec)}</span></td><td><span class="cell-icon">${ICON_BARS}${fmtBytes(s.bytes_used)}</span></td><td>${actCell}</td>`;
          sb.appendChild(tr);
        });
      }

      currentRates = Array.isArray(d.rates) ? d.rates : [];
      const rb = $('ratesAdminBody');
      rb.innerHTML = '';
      if (currentRates.length === 0) {
        rb.innerHTML = '<tr><td colspan="5" style="text-align:center;color:#94a3b8;padding:18px;">No rates configured</td></tr>';
      } else {
        currentRates.forEach((r, idx) => {
          const tr = document.createElement('tr');
          const hrs = r.minutes >= 60 ? `${(r.minutes / 60).toFixed(r.minutes % 60 ? 1 : 0)} hr` : `${r.minutes} min`;
          const downM = (r.down_kbps / 1024).toFixed(0);
          const upM = (r.up_kbps / 1024).toFixed(0);
          const cap = r.data_mb > 0 ? `${r.data_mb} MB` : 'Unlimited';
          tr.innerHTML = `<td class="rate-php">PHP ${r.pesos}</td><td><span class="cell-icon">${ICON_CLOCK}${hrs}</span></td><td>${downM} / ${upM} Mbps</td><td>${cap}</td><td><div style="display:flex;gap:6px;"><button class="btn btn-primary btn-sm" data-editr="${idx}">Edit</button><button class="btn btn-danger btn-sm" data-delr="${idx}">${ICON_TRASH} Delete</button></div></td>`;
          rb.appendChild(tr);
        });
      }

      const vb = $('vouchersBody');
      vb.innerHTML = '';
      if (d.vouchers.length === 0) {
        vb.innerHTML = '<tr><td colspan="4" style="text-align:center;color:#94a3b8;padding:18px;">No unused vouchers</td></tr>';
      } else {
        d.vouchers.forEach((v) => {
          const tr = document.createElement('tr');
          tr.innerHTML = `<td><button type="button" class="code-chip" data-copy="${v.code}" title="Click to copy">${v.code}${ICON_COPY}</button></td><td><span class="cell-icon">${ICON_CLOCK}${v.minutes} min</span></td><td class="val-php">PHP ${v.pesos}</td><td><button class="btn btn-danger btn-sm" data-delv="${v.code}">${ICON_TRASH} Delete</button></td>`;
          vb.appendChild(tr);
        });
      }

      // Enforce Read-Only UI state across dashboard controls except License, Firmware/Stock Updater, Check-Updates, and Copy chips
      document.querySelectorAll('#dash button, #dash input, #dash select').forEach((el) => {
        if (el.closest('#licenseCard') || el.closest('#fwCard') || el.closest('#fhStockCard') || el.id === 'btnCheckUpdate' || el.dataset.copy) return;
        el.disabled = !isLicensed;
      });
      document.querySelectorAll('#dash .card').forEach((c) => {
        if (c.id === 'licenseCard' || c.id === 'updateCard' || c.id === 'fwCard' || c.id === 'fhStockCard') return;
        c.classList.toggle('readonly-dim', !isLicensed);
      });

      if (!pollTimer) pollTimer = setInterval(loadDashboard, 5000);
    } catch (e) {
      $('loginMsg').textContent = e.message;
      $('loginCard').classList.remove('hidden');
      $('dash').classList.add('hidden');
      if ($('fhUpgradeShortcut')) $('fhUpgradeShortcut').classList.add('hidden');
      if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
    }
  }

  $('btnLogin').addEventListener('click', () => {
    const u = $('adminUser').value.trim();
    const p = $('adminPass').value.trim();
    if (!u || !p) {
      $('loginMsg').textContent = 'Enter both username and password.';
      return;
    }
    token = `${u}:${p}`;
    sessionStorage.setItem('openwifi_admin', token);
    loadDashboard();
  });

  $('adminUser').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') $('adminPass').focus();
  });

  $('btnLogout').addEventListener('click', () => {
    token = '';
    sessionStorage.removeItem('openwifi_admin');
    if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
    $('adminPass').value = '';
    $('loginMsg').textContent = '';
    $('roleBadge').classList.add('hidden');
    $('btnLogout').classList.add('hidden');
    $('dash').classList.add('hidden');
      if ($('fhUpgradeShortcut')) $('fhUpgradeShortcut').classList.add('hidden');
    $('loginCard').classList.remove('hidden');
  });

  async function saveAccount(target, userInputId, pwInputId) {
    const username = $(userInputId).value.trim();
    const pw = $(pwInputId).value.trim();
    const msg = $('pwMsg');
    if (!username && !pw) {
      msg.className = 'msg err';
      msg.textContent = 'Enter a new username or password.';
      return;
    }
    if (username && username.length < 3) {
      msg.className = 'msg err';
      msg.textContent = 'Username must be at least 3 characters.';
      return;
    }
    if (pw && pw.length < 4) {
      msg.className = 'msg err';
      msg.textContent = 'Password must be at least 4 characters.';
      return;
    }
    try {
      await adminApi('account-save', 'POST', { target, username, new_password: pw });
      $(pwInputId).value = '';
      if (target === 'admin') {
        const parts = token.split(':');
        const nextU = username || parts[0];
        const nextP = pw || parts.slice(1).join(':');
        token = `${nextU}:${nextP}`;
        sessionStorage.setItem('openwifi_admin', token);
      }
      msg.className = 'msg';
      msg.textContent = `✓ ${target === 'admin' ? 'Admin' : 'Operator'} account updated!`;
      loadDashboard();
    } catch (e) {
      msg.className = 'msg err';
      msg.textContent = e.message;
    }
  }

  $('btnSaveAdminPw').addEventListener('click', () => saveAccount('admin', 'newAdminUser', 'newAdminPw'));
  if ($('btnSaveOpPw')) $('btnSaveOpPw').addEventListener('click', () => saveAccount('operator', 'newOpUser', 'newOpPw'));

  $('btnSaveGpio').addEventListener('click', async () => {
    const chip = $('gpioChip').value.trim() || 'gpiochip0';
    const pulse_pin = Number($('gpioPulse').value);
    const relay_pin = Number($('gpioRelay').value);
    const powercut = $('chkPowercut').checked;
    const relay_active_high = $('chkRelayHigh').checked;
    const msg = $('gpioMsg');
    if (Number.isNaN(pulse_pin) || Number.isNaN(relay_pin) || pulse_pin === relay_pin) {
      msg.className = 'msg err';
      msg.textContent = 'Pulse pin and Relay pin must be valid and different.';
      return;
    }
    try {
      await adminApi('gpio-save', 'POST', { chip, pulse_pin, relay_pin, powercut, relay_active_high });
      const pLabel = $('gpioPulse').selectedOptions[0]?.text || pulse_pin;
      const rLabel = $('gpioRelay').selectedOptions[0]?.text || relay_pin;
      msg.className = 'msg';
      msg.textContent = `✓ Saved! Coin Pulse: ${pLabel} | Relay: ${rLabel} | Powercut: ${powercut ? 'ON' : 'OFF'}`;
      loadDashboard();
    } catch (e) {
      msg.className = 'msg err';
      msg.textContent = e.message;
    }
  });

  $('adminPass').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') $('btnLogin').click();
  });

  $('chkAntiTether').addEventListener('change', async (e) => {
    await adminApi('toggle-antitether', 'POST', { enabled: e.target.checked });
  });

  if ($('chkAntiVpn')) {
    $('chkAntiVpn').addEventListener('change', async (e) => {
      await adminApi('toggle-antivpn', 'POST', { enabled: e.target.checked });
    });
  }

  $('chkAdultShield').addEventListener('change', async (e) => {
    await adminApi('toggle-shield', 'POST', { enabled: e.target.checked });
  });

  $('btnGrant').addEventListener('click', async () => {
    await adminApi('grant', 'POST', {
      mac: $('grantMac').value.trim(),
      ip: $('grantIp').value.trim(),
      minutes: Number($('grantMin').value) || 60,
    });
    loadDashboard();
  });

  $('btnAddRate').addEventListener('click', async () => {
    const pesos = Number($('ratePesos').value);
    const minutes = Number($('rateMin').value);
    const downMbps = Number($('rateDown').value) || 10;
    const upMbps = Number($('rateUp').value) || 5;
    const dataMb = Math.max(0, Number($('rateMb').value) || 0);
    const msg = $('ratesMsg');
    if (!pesos || pesos < 1 || !minutes || minutes < 1) {
      msg.className = 'msg err';
      msg.textContent = 'Enter valid PHP amount and minutes.';
      return;
    }
    const next = currentRates.filter((r) => r.pesos !== pesos);
    next.push({
      pesos,
      minutes,
      down_kbps: Math.round(downMbps * 1024),
      up_kbps: Math.round(upMbps * 1024),
      data_mb: dataMb,
    });
    next.sort((a, b) => a.pesos - b.pesos);
    try {
      await adminApi('rates-save', 'POST', { rates: next });
      $('ratePesos').value = '';
      $('rateMin').value = '';
      $('btnAddRate').textContent = '+ Add Rate';
      msg.className = 'msg';
      msg.textContent = `✓ Saved PHP ${pesos} (${minutes} min) rate.`;
      loadDashboard();
    } catch (e) {
      msg.className = 'msg err';
      msg.textContent = e.message;
    }
  });

  $('btnGenVoucher').addEventListener('click', async () => {
    await adminApi('voucher-create', 'POST', {
      minutes: Number($('vchMin').value) || 60,
      pesos: Number($('vchPesos').value) || 5,
    });
    loadDashboard();
  });

  if ($('btnActivateOnline')) {
    $('btnActivateOnline').addEventListener('click', async () => {
      const btn = $('btnActivateOnline');
      const msg = $('licMsg');
      const val = $('licKeyInput') ? $('licKeyInput').value.trim() : '';
      const isOfflineTok = /^OPW1\.[^.\s]+\.[^.\s]+$/.test(val);
      const isKey = /^opw-.{11}$/.test(val);
      if (!isOfflineTok && !isKey) {
        msg.className = 'msg err';
        msg.textContent = 'Enter a valid License Key (opw-...) or Offline Token (OPW1....).';
        return;
      }
      btn.disabled = true;
      msg.className = 'msg';
      msg.textContent = isOfflineTok ? 'Verifying Ed25519 offline token...' : 'Activating yearly license key...';
      try {
        if (isOfflineTok) {
          await adminApi('license-install-offline', 'POST', { token: val });
        } else {
          try {
            await adminApi('license-activate', 'POST', { license_key: val });
          } catch (routerErr) {
            if (!/Unable to reach license server/i.test(routerErr.message || '')) throw routerErr;
            // Fallback: try activating directly from the browser (modern TLS) and install signed OPW1 token offline
            msg.textContent = 'Router TLS unavailable — trying browser activation...';
            const hwId = ($('btnCopyHwid') && $('btnCopyHwid').dataset.copy) || '';
            const cRes = await fetch('https://open-pisowifi-license.gabrieljohnrg01.workers.dev/api/v1/activate-key', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ license_key: val, hw_id: hwId, platform: 'router' }),
            });
            const cData = await cRes.json().catch(() => ({}));
            if (!cRes.ok || !cData.ok || !cData.offline_token) {
              throw new Error(cData.error || routerErr.message);
            }
            await adminApi('license-install-offline', 'POST', { token: cData.offline_token });
          }
        }
        if ($('licKeyInput')) $('licKeyInput').value = '';
        msg.className = 'msg';
        msg.textContent = '✓ License activated! Yearly subscription is now active.';
        loadDashboard();
      } catch (e) {
        msg.className = 'msg err';
        msg.textContent = e.message || 'Activation failed';
      } finally {
        btn.disabled = false;
      }
    });
  }

  if ($('btnActivateOffline')) {
    $('btnActivateOffline').addEventListener('click', async () => {
      const btn = $('btnActivateOffline');
      const msg = $('licMsg');
      const tok = $('licOfflineToken').value.trim();
      if (!tok) { msg.className = 'msg err'; msg.textContent = 'Paste an OPW1.... offline license token first.'; return; }
      btn.disabled = true;
      msg.className = 'msg';
      msg.textContent = 'Verifying Ed25519 signature...';
      try {
        await adminApi('license-install-offline', 'POST', { token: tok });
        $('licOfflineToken').value = '';
        msg.className = 'msg';
        msg.textContent = 'Offline yearly license verified and installed!';
        loadDashboard();
      } catch (e) {
        msg.className = 'msg err';
        msg.textContent = e.message || 'Invalid offline token';
      } finally {
        btn.disabled = false;
      }
    });
  }

  if ($('btnCheckUpdate')) {
    $('btnCheckUpdate').addEventListener('click', async () => {
      const btn = $('btnCheckUpdate');
      const msg = $('updateMsg');
      btn.disabled = true;
      msg.className = 'msg';
      msg.textContent = 'Checking for updates...';
      try {
        const res = await adminApi('check-update', 'POST', {});
        if (res.up_to_date) {
          msg.className = 'msg';
          msg.textContent = `You're up to date (${res.current}).`;
        } else {
          msg.className = 'msg';
          const note = res.message ? ` — ${res.message}` : '';
          msg.textContent = `Update available: ${res.latest} (installed: ${res.current})${note}`;
        }
      } catch (e) {
        msg.className = 'msg err';
        msg.textContent = e.message || 'Unable to check for updates';
      } finally {
        btn.disabled = false;
      }
    });
  }

  $('fwFile').addEventListener('change', (e) => {
    const f = e.target.files[0];
    $('fwFileName').textContent = f ? f.name : 'No file chosen';
  });

  $('btnFlash').addEventListener('click', () => {
    const file = $('fwFile').files[0];
    const msg = $('flashMsg');
    const btn = $('btnFlash');
    const wrap = $('fwProgressWrap');
    const bar = $('fwProgressBar');
    const lbl = $('fwProgressLabel');
    const pctEl = $('fwProgressPct');
    if (!file) { msg.className = 'msg err'; msg.textContent = 'Select a .bin firmware file first.'; return; }
    if (!confirm(`Flash "${file.name}"? Do not unplug the router while flashing.`)) return;

    const keep = $('fwKeep').checked ? '1' : '0';
    btn.disabled = true;
    msg.className = 'msg';
    msg.textContent = '';
    wrap.classList.remove('hidden');
    bar.classList.remove('pulse');
    bar.style.width = '0%';
    lbl.textContent = 'Uploading firmware...';
    pctEl.textContent = '0%';

    const xhr = new XMLHttpRequest();
    xhr.open('POST', `/cgi-bin/flash?keep=${keep}`, true);
    xhr.setRequestHeader('Authorization', `Bearer ${token}`);
    xhr.setRequestHeader('Content-Type', 'application/octet-stream');

    xhr.upload.onprogress = (ev) => {
      if (!ev.lengthComputable) return;
      const pct = Math.min(100, Math.round((ev.loaded / ev.total) * 100));
      const mbLoaded = (ev.loaded / 1048576).toFixed(1);
      const mbTotal = (ev.total / 1048576).toFixed(1);
      bar.style.width = `${pct}%`;
      pctEl.textContent = `${pct}%`;
      if (pct < 100) {
        lbl.textContent = `Uploading firmware (${mbLoaded} / ${mbTotal} MB)...`;
      } else {
        lbl.textContent = 'Verifying image with sysupgrade -T...';
        bar.classList.add('pulse');
      }
    };

    xhr.onload = () => {
      let data = {};
      try { data = JSON.parse(xhr.responseText || '{}'); } catch (_) {}
      if (xhr.status >= 200 && xhr.status < 300) {
        msg.className = 'msg';
        msg.textContent = data.message || 'Image verified! Flashing and rebooting...';
        bar.classList.add('pulse');
        let sec = 90;
        const tick = setInterval(() => {
          sec--;
          const p = Math.min(100, Math.round(((90 - sec) / 90) * 100));
          bar.style.width = `${p}%`;
          pctEl.textContent = `${p}%`;
          lbl.textContent = sec > 0
            ? `Flashing & rebooting router — do not unplug (${sec}s)...`
            : 'Reconnecting to router...';
          if (sec <= 0) {
            clearInterval(tick);
            window.location.reload();
          }
        }, 1000);
      } else {
        bar.classList.remove('pulse');
        wrap.classList.add('hidden');
        btn.disabled = false;
        msg.className = 'msg err';
        msg.textContent = data.error || `Flash failed (HTTP ${xhr.status})`;
      }
    };

    xhr.onerror = () => {
      bar.classList.remove('pulse');
      wrap.classList.add('hidden');
      btn.disabled = false;
      msg.className = 'msg err';
      msg.textContent = 'Upload interrupted — check connection to router.';
    };

    xhr.send(file);
  });

  if ($('cbOtaFile')) {
    $('cbOtaFile').addEventListener('change', () => {
      const f = $('cbOtaFile').files[0];
      if ($('cbOtaFileName')) $('cbOtaFileName').textContent = f ? `${f.name} (${(f.size / 1024).toFixed(0)} KB)` : 'No file chosen';
    });
  }

  if ($('btnUploadCbOta')) {
    $('btnUploadCbOta').addEventListener('click', () => {
      const file = $('cbOtaFile') && $('cbOtaFile').files[0];
      const msg = $('cbOtaMsg');
      const btn = $('btnUploadCbOta');
      const wrap = $('cbOtaProgressWrap');
      const bar = $('cbOtaProgressBar');
      const pctEl = $('cbOtaProgressPct');
      const lbl = $('cbOtaProgressLabel');
      if (!file) { msg.className = 'msg err'; msg.textContent = 'Select an ESP8266 .bin firmware file first.'; return; }
      if (file.size < 32768 || file.size > 524288) {
        msg.className = 'msg err';
        msg.textContent = 'Invalid ESP8266 .bin size (expected 32 KB – 512 KB).';
        return;
      }
      btn.disabled = true;
      msg.className = 'msg';
      msg.textContent = '';
      wrap.classList.remove('hidden');
      bar.style.width = '0%';
      pctEl.textContent = '0%';
      lbl.textContent = `Uploading ${file.name}...`;

      const xhr = new XMLHttpRequest();
      xhr.open('POST', '/cgi-bin/coinbox-ota', true);
      xhr.setRequestHeader('Authorization', `Bearer ${token}`);
      xhr.setRequestHeader('Content-Type', 'application/octet-stream');

      xhr.upload.onprogress = (ev) => {
        if (!ev.lengthComputable) return;
        const pct = Math.min(100, Math.round((ev.loaded / ev.total) * 100));
        bar.style.width = `${pct}%`;
        pctEl.textContent = `${pct}%`;
        lbl.textContent = pct < 100 ? `Uploading (${Math.round(ev.loaded / 1024)} / ${Math.round(ev.total / 1024)} KB)...` : 'Verifying ESP8266 0xE9 header...';
      };

      xhr.onload = () => {
        btn.disabled = false;
        let data = {};
        try { data = JSON.parse(xhr.responseText || '{}'); } catch (_) {}
        if (xhr.status >= 200 && xhr.status < 300 && data.ok) {
          bar.style.width = '100%';
          pctEl.textContent = '100%';
          lbl.textContent = 'Staged for Wi-Fi OTA!';
          msg.className = 'msg';
          msg.textContent = `✓ Staged OTA ${data.ota_id} (${Math.round((data.size || 0) / 1024)} KB). Connected ESP8266 coinboxes will auto-update over Wi-Fi within ~30s.`;
          if ($('cbOtaFile')) $('cbOtaFile').value = '';
          if ($('cbOtaFileName')) $('cbOtaFileName').textContent = 'No file chosen';
          loadDashboard();
        } else {
          wrap.classList.add('hidden');
          msg.className = 'msg err';
          msg.textContent = data.error || `Upload failed (HTTP ${xhr.status})`;
        }
      };

      xhr.onerror = () => {
        btn.disabled = false;
        wrap.classList.add('hidden');
        msg.className = 'msg err';
        msg.textContent = 'Upload interrupted — check connection to router.';
      };

      xhr.send(file);
    });
  }

  if ($('btnSaveCbPins')) {
    $('btnSaveCbPins').addEventListener('click', async () => {
      const msg = $('cbPinsMsg');
      const pulse_pin = Number($('cbPulsePin').value);
      const relay_pin = Number($('cbRelayPin').value);
      const relay_active_high = $('cbRelayHigh').value === 'true';
      if (pulse_pin === relay_pin) {
        msg.className = 'msg err';
        msg.textContent = 'Coin Pulse pin and Relay pin must be different.';
        return;
      }
      msg.className = 'msg';
      msg.textContent = 'Saving pin config...';
      try {
        await adminApi('coinbox-pins', 'POST', { pulse_pin, relay_pin, relay_active_high });
        msg.className = 'msg';
        msg.textContent = '✓ Saved! Connected ESP8266 v1.2.0+ nodes will apply the new pins automatically within ~1s.';
        loadDashboard();
      } catch (e) {
        msg.className = 'msg err';
        msg.textContent = e.message;
      }
    });
  }

  if ($('btnClearCbOta')) {
    $('btnClearCbOta').addEventListener('click', async () => {
      const msg = $('cbOtaMsg');
      try {
        const res = await fetch('/cgi-bin/coinbox-ota?action=clear', {
          method: 'POST',
          headers: { Authorization: `Bearer ${token}` },
        });
        const data = await res.json();
        if (!res.ok) throw new Error(data.error || 'Clear failed');
        msg.className = 'msg';
        msg.textContent = 'Staged Wi-Fi OTA firmware cleared.';
        loadDashboard();
      } catch (e) {
        msg.className = 'msg err';
        msg.textContent = e.message;
      }
    });
  }

  document.addEventListener('click', async (e) => {
    const btn = e.target.closest('[data-kick],[data-delv],[data-delr],[data-editr],[data-copy]');
    if (!btn) return;
    if (btn.dataset.kick) {
      await adminApi('kick', 'POST', { mac: btn.dataset.kick });
      return loadDashboard();
    }
    if (btn.dataset.delv) {
      await adminApi('voucher-delete', 'POST', { code: btn.dataset.delv });
      return loadDashboard();
    }
    if (btn.dataset.editr !== undefined) {
      const r = currentRates[Number(btn.dataset.editr)];
      if (!r) return;
      $('ratePesos').value = r.pesos;
      $('rateMin').value = r.minutes;
      $('rateDown').value = Math.round(r.down_kbps / 1024);
      $('rateUp').value = Math.round(r.up_kbps / 1024);
      $('rateMb').value = r.data_mb || 0;
      $('btnAddRate').textContent = 'Save Rate';
      $('ratesMsg').className = 'msg';
      $('ratesMsg').textContent = `Editing PHP ${r.pesos} — update values above and click Save Rate.`;
      $('rateMin').focus();
      return;
    }
    if (btn.dataset.delr !== undefined) {
      const idx = Number(btn.dataset.delr);
      const next = currentRates.filter((_, i) => i !== idx);
      await adminApi('rates-save', 'POST', { rates: next });
      return loadDashboard();
    }
    if (btn.dataset.copy) {
      try {
        await navigator.clipboard.writeText(btn.dataset.copy);
        const orig = btn.innerHTML;
        btn.textContent = 'Copied!';
        setTimeout(() => { btn.innerHTML = orig; }, 1000);
      } catch (_) {}
    }
  });

  if ($('btnLocalUpgrade')) {
    const message = $('localUpgradeMessage');
    const links = $('localUpgradeLinks');
    const close = $('btnLocalUpgradeClose');
    $('btnLocalUpgrade').addEventListener('click', async () => {
      $('btnLocalUpgrade').disabled = true;
      message.textContent = 'Opening FiberHome management access?';
      try {
        const result = await adminApi('local-upgrade-open', 'POST', {});
        $('localUpgradePage').href = result.url;
        $('localUpgradeHome').href = result.home;
        links.classList.remove('hidden');
        close.classList.toggle('hidden', !result.temporary);
        message.textContent = result.temporary
          ? 'Guest management access expires in 15 minutes. Choose the BIN in the native updater.'
          : 'Choose the BIN in the native updater.';
      } catch (error) {
        message.textContent = error.message;
      } finally {
        $('btnLocalUpgrade').disabled = false;
      }
    });
    close.addEventListener('click', async () => {
      try {
        await adminApi('local-upgrade-close', 'POST', {});
        links.classList.add('hidden');
        close.classList.add('hidden');
        message.textContent = 'Temporary management access closed.';
      } catch (error) {
        message.textContent = error.message;
      }
    });
  }

  if (token) loadDashboard();
})();
