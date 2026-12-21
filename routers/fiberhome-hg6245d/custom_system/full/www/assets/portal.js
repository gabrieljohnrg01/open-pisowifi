(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  let remainingSec = 0;
  let sessionState = 'disconnected';
  let lastRatesKey = '';
  let lastSlotPesos = 0;
  let audioCtx = null;
  let isSlotOpen = false;
  let pollHandle = null;
  let inflight = false;

  function unlockAudio() {
    try {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) return;
      if (!audioCtx) audioCtx = new AC();
      if (audioCtx.state === 'suspended') audioCtx.resume();
    } catch (_) {}
  }

  // Synthesized crisp coin-detected beep (zero MP3 files needed)
  function playCoinBeep() {
    try {
      unlockAudio();
      if (!audioCtx) return;
      const now = audioCtx.currentTime;
      const osc = audioCtx.createOscillator();
      const gain = audioCtx.createGain();
      osc.type = 'sine';
      osc.frequency.setValueAtTime(987.77, now);        // B5
      osc.frequency.setValueAtTime(1318.51, now + 0.08); // E6
      gain.gain.setValueAtTime(0.001, now);
      gain.gain.exponentialRampToValueAtTime(0.24, now + 0.015);
      gain.gain.exponentialRampToValueAtTime(0.001, now + 0.24);
      osc.connect(gain);
      gain.connect(audioCtx.destination);
      osc.start(now);
      osc.stop(now + 0.25);
    } catch (_) {}
  }

  function playSuccessChime() {
    try {
      unlockAudio();
      if (!audioCtx) return;
      const now = audioCtx.currentTime;
      [523.25, 659.25, 783.99].forEach((freq, i) => {
        const osc = audioCtx.createOscillator();
        const gain = audioCtx.createGain();
        osc.type = 'triangle';
        osc.frequency.setValueAtTime(freq, now + i * 0.07);
        gain.gain.setValueAtTime(0.001, now + i * 0.07);
        gain.gain.exponentialRampToValueAtTime(0.18, now + i * 0.07 + 0.015);
        gain.gain.exponentialRampToValueAtTime(0.001, now + i * 0.07 + 0.2);
        osc.connect(gain);
        gain.connect(audioCtx.destination);
        osc.start(now + i * 0.07);
        osc.stop(now + i * 0.07 + 0.22);
      });
    } catch (_) {}
  }

  const ICON_CLOCK = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg>';
  const ICON_SPEED = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 14l4-4"/><path d="M3.34 19a10 10 0 1 1 17.32 0"/></svg>';

  function fmtTime(sec) {
    sec = Math.max(0, Math.floor(sec));
    const h = String(Math.floor(sec / 3600)).padStart(2, '0');
    const m = String(Math.floor((sec % 3600) / 60)).padStart(2, '0');
    const s = String(sec % 60).padStart(2, '0');
    return `${h}:${m}:${s}`;
  }

  function setMsg(text, isError = false) {
    const el = $('msgBox');
    el.className = isError ? 'msg err' : 'msg';
    el.textContent = text || '';
  }

  async function api(action, method = 'GET', body = null) {
    const opts = { method, headers: {} };
    if (body) {
      opts.headers['Content-Type'] = 'application/json';
      opts.body = JSON.stringify(body);
    }
    const res = await fetch(`/cgi-bin/api?action=${encodeURIComponent(action)}`, opts);
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Request failed');
    return data;
  }

  function updateRingState() {
    const ring = $('timerRing');
    const sub = $('timerSub');
    if (!ring) return;
    ring.classList.remove('state-paused', 'state-low', 'state-off');
    if (sessionState === 'active') {
      if (remainingSec > 0 && remainingSec <= 300) {
        ring.classList.add('state-low');
        sub.textContent = 'Low Time';
      } else {
        sub.textContent = 'Active';
      }
    } else if (sessionState === 'paused') {
      ring.classList.add('state-paused');
      sub.textContent = 'Paused';
    } else {
      ring.classList.add('state-off');
      sub.textContent = 'Offline';
    }
  }

  function triggerBurst() {
    const ring = $('timerRing');
    if (!ring) return;
    ring.classList.remove('ring-burst');
    void ring.offsetWidth;
    ring.classList.add('ring-burst');
  }

  function renderStatus(d) {
    document.getElementById('rp2725Bandwidth').hidden = d.bandwidth_enforced !== false;
    if (d.title && d.title !== 'OpenPisoWiFi') {
      const clean = d.title.replace(/^OpenPisoWiFi\s*/i, '');
      $('portalTitle').innerHTML = `Open<span class="accent">PisoWiFi</span>${clean ? ` <small style="font-size:0.7em;font-weight:500;color:#cbd5e1">${clean}</small>` : ''}`;
    }
    $('deviceInfo').textContent = d.mac || '--';
    $('ipInfo').textContent = d.ip || '--';

    sessionState = d.state;
    remainingSec = d.remaining_sec || 0;
    $('timerDisplay').textContent = fmtTime(remainingSec);
    updateRingState();

    const badge = $('statusBadge');
    badge.className = 'badge ' + (
      sessionState === 'active' ? 'badge-on' :
      sessionState === 'paused' ? 'badge-pause' : 'badge-off'
    );
    badge.textContent = sessionState === 'active' ? 'Connected' :
                        sessionState === 'paused' ? 'Paused' : 'Disconnected';

    const wanOnline = d.wan_online !== false;
    const cbOnline = d.coinbox_online !== false;
    const btnCoin = $('btnInsertCoin');
    btnCoin.disabled = !wanOnline || !cbOnline;
    if (!wanOnline) {
      btnCoin.title = 'Internet is currently unavailable';
      setMsg('Internet is currently unavailable — coin slot is disabled.', true);
    } else if (!cbOnline) {
      btnCoin.title = 'Coin slot is currently inactive';
      setMsg('Coin slot is currently inactive — please use a voucher or contact operator.', true);
    } else if ($('msgBox').textContent.includes('coin slot is disabled') || $('msgBox').textContent.includes('Coin slot is currently inactive')) {
      setMsg('');
    }

    $('btnPause').classList.toggle('hidden', sessionState !== 'active');
    $('btnResume').classList.toggle('hidden', sessionState !== 'paused');

    const slotOpen = Boolean(d.slot && d.slot.owner === 'self');
    isSlotOpen = slotOpen;
    $('coinModal').classList.toggle('hidden', !slotOpen);
    if (slotOpen) {
      const secLeft = d.slot.seconds_left || 0;
      const pesos = d.slot.pesos || 0;
      $('slotCountdown').textContent = secLeft;
      $('slotPesos').textContent = pesos;
      const bar = $('slotBar');
      if (bar) bar.style.width = `${Math.min(100, Math.max(0, (secLeft / 60) * 100))}%`;
      if (pesos > lastSlotPesos) {
        playCoinBeep();
        const wrap = $('coinTotalWrap');
        if (wrap) {
          wrap.classList.remove('coin-bump');
          void wrap.offsetWidth;
          wrap.classList.add('coin-bump');
        }
      }
      lastSlotPesos = pesos;
    } else {
      lastSlotPesos = 0;
    }

    // Only rebuild rates table when rates change
    const ratesKey = JSON.stringify(d.rates || []);
    if (ratesKey !== lastRatesKey) {
      lastRatesKey = ratesKey;
      const tbody = $('ratesBody');
      tbody.innerHTML = '';
      (d.rates || []).forEach((r) => {
        const tr = document.createElement('tr');
        const hrs = r.minutes >= 60 ? `${(r.minutes / 60).toFixed(r.minutes % 60 ? 1 : 0)} hr` : `${r.minutes} min`;
        tr.innerHTML = `<td class="rate-php">PHP ${r.pesos}</td><td><span class="cell-icon">${ICON_CLOCK}${hrs}</span></td>`;
        tbody.appendChild(tr);
      });
    }
  }

  async function refresh() {
    if (inflight) return;
    inflight = true;
    try {
      renderStatus(await api('status'));
    } catch (e) {
      setMsg(e.message, true);
    } finally {
      inflight = false;
      schedulePoll();
    }
  }

  function schedulePoll() {
    if (pollHandle) clearTimeout(pollHandle);
    // Adaptive polling: 600ms while coin slot is open (instant coin beep), 5000ms when idle
    pollHandle = setTimeout(refresh, isSlotOpen ? 600 : 5000);
  }

  $('btnInsertCoin').addEventListener('click', async () => {
    unlockAudio();
    setMsg('');
    try { await api('slot-open', 'POST'); await refresh(); }
    catch (e) { setMsg(e.message, true); }
  });

  $('btnCloseCoin').addEventListener('click', async () => {
    if (lastSlotPesos > 0) {
      if (!confirm(`You have PHP ${lastSlotPesos} inserted. Click OK to claim it now, or Cancel to keep inserting.`)) return;
      $('btnClaim').click();
      return;
    }
    try { await api('slot-close', 'POST'); await refresh(); }
    catch (e) { setMsg(e.message, true); }
  });

  $('btnClaim').addEventListener('click', async () => {
    setMsg('');
    try {
      const r = await api('claim', 'POST');
      setMsg(`✓ Added +${r.minutes_added} min!`);
      playSuccessChime();
      triggerBurst();
      await refresh();
    } catch (e) { setMsg(e.message, true); }
  });

  $('btnPause').addEventListener('click', async () => {
    try { await api('pause', 'POST'); await refresh(); }
    catch (e) { setMsg(e.message, true); }
  });

  $('btnResume').addEventListener('click', async () => {
    try { await api('resume', 'POST'); await refresh(); }
    catch (e) { setMsg(e.message, true); }
  });

  $('btnVoucher').addEventListener('click', async () => {
    const code = $('voucherInput').value.trim();
    if (!code) return setMsg('Enter a voucher code first.', true);
    try {
      const r = await api('voucher', 'POST', { code });
      $('voucherInput').value = '';
      setMsg(`✓ Voucher redeemed: +${r.minutes_added} min`);
      triggerBurst();
      await refresh();
    } catch (e) { setMsg(e.message, true); }
  });

  $('voucherInput').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') $('btnVoucher').click();
  });

  setInterval(() => {
    if (sessionState === 'active' && remainingSec > 0) {
      remainingSec--;
      $('timerDisplay').textContent = fmtTime(remainingSec);
      if (remainingSec === 300) updateRingState();
    }
  }, 1000);

  refresh();
})();
