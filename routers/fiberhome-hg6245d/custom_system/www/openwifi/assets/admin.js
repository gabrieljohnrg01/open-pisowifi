const $ = id => document.getElementById(id);
let token = '';
let poll;
async function api(path, options = {}) {
  const result = await fetch(path, { ...options, headers: { Authorization: `Bearer ${token}` } });
  if (!result.ok) throw new Error(await result.text());
  return result.json();
}
async function refresh() {
  const data = await api('/admin/status');
  $('vouchers').textContent = data.vouchers;
  $('sessions').textContent = data.sessions;
  $('access').textContent = data.networkAccess ? 'Internet access enabled' : 'Internet access control is pending.';
}
function signOut() {
  clearInterval(poll);
  token = '';
  $('token').value = '';
  $('generated').textContent = '';
  $('dashboard').classList.add('hidden');
  $('loginCard').classList.remove('hidden');
}
$('login').addEventListener('submit', async event => {
  event.preventDefault();
  token = $('token').value;
  try {
    await refresh();
    $('token').value = '';
    $('loginCard').classList.add('hidden');
    $('dashboard').classList.remove('hidden');
    $('message').textContent = '';
    poll = setInterval(() => refresh().catch(error => { signOut(); $('message').textContent = error.message; }), 10000);
  } catch (error) {
    signOut();
    $('message').textContent = error.message;
  }
});
$('logout').addEventListener('click', signOut);
$('create').addEventListener('submit', async event => {
  event.preventDefault();
  try {
    const data = await api('/admin/vouchers', { method: 'POST', body: $('minutes').value });
    $('generated').textContent = data.code;
    await refresh();
    $('message').textContent = '';
  } catch (error) {
    $('message').textContent = error.message;
  }
});
