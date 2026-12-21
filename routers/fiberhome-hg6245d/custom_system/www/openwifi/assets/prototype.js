async function refresh() {
  try {
    const reply = await fetch('/session');
    if (!reply.ok) throw new Error('Session unavailable');
    const { seconds, networkAccess } = await reply.json();
    const duration = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60];
    document.querySelector('#session').textContent = duration.map(n => String(n).padStart(2, '0')).join(':');
    document.querySelector('#access').textContent = networkAccess ? 'Internet access enabled' : 'Internet access control is pending.';
  } catch {
    document.querySelector('#session').textContent = '--:--:--';
    document.querySelector('#access').textContent = 'Session status unavailable';
  }
}
refresh();
setInterval(refresh, 3000);
