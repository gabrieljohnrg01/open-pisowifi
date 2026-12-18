/**
 * Ed25519 signing in OpenWrt `usign` wire format using standard Web Crypto API.
 * Works identically in Cloudflare Workers and Node.js 20+.
 */

export function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function bytesToB64(bytes) {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

export function parsePrivateKeySecret(secretJson) {
  const parsed = JSON.parse(secretJson);
  if (!parsed || !parsed.key_id_b64 || !parsed.pkcs8_b64) {
    throw new Error('Invalid LICENSE_PRIVATE_KEY secret format');
  }
  const keyId = b64ToBytes(parsed.key_id_b64);
  if (keyId.length !== 8) throw new Error('key_id must be exactly 8 bytes');
  return {
    keyId,
    pkcs8: b64ToBytes(parsed.pkcs8_b64),
    rawPub: parsed.pub_b64 ? b64ToBytes(parsed.pub_b64) : null,
  };
}

/**
 * Canonical shell-safe license.dat body verified on the router via `usign -V`.
 */
export function buildLicensePayload({ hwId, operatorName, issuedAt, expiresAt, issuer = 'OpenPisoWiFi' }) {
  const safeOp = String(operatorName || 'Operator').replace(/[^A-Za-z0-9 ._-]/g, '').trim() || 'Operator';
  const safeIssuer = String(issuer || 'OpenPisoWiFi').replace(/[^A-Za-z0-9 ._-]/g, '').trim();
  return [
    `ISSUER='${safeIssuer}'`,
    `PLAN='yearly'`,
    `HW_ID='${hwId}'`,
    `OPERATOR='${safeOp}'`,
    `ISSUED_AT=${issuedAt}`,
    `EXPIRES_AT=${expiresAt}`,
    '',
  ].join('\n');
}

/**
 * Sign a license payload string and return an OpenWrt `usign`-compatible `.sig` string.
 * Wire format: "Ed" (2B) + keyId (8B) + Ed25519 signature (64B) = 74 bytes base64.
 */
export async function signForUsign(payloadText, secretJson) {
  const { keyId, pkcs8 } = parsePrivateKeySecret(secretJson);
  const cryptoKey = await crypto.subtle.importKey(
    'pkcs8',
    pkcs8,
    { name: 'Ed25519' },
    false,
    ['sign']
  );
  const data = new TextEncoder().encode(payloadText);
  const sigBuf = await crypto.subtle.sign('Ed25519', cryptoKey, data);
  const sigBytes = new Uint8Array(sigBuf);
  if (sigBytes.length !== 64) throw new Error('Unexpected Ed25519 signature length');

  const combined = new Uint8Array(2 + 8 + 64);
  combined[0] = 0x45; // 'E'
  combined[1] = 0x64; // 'd'
  combined.set(keyId, 2);
  combined.set(sigBytes, 10);

  return `untrusted comment: OpenPisoWiFi license\n${bytesToB64(combined)}\n`;
}

/**
 * Pack payload + sig into a single-line offline activation token for pasting into /admin.
 */
export function packOfflineToken(payloadText, sigText) {
  const datB64 = bytesToB64(new TextEncoder().encode(payloadText));
  const sigB64 = bytesToB64(new TextEncoder().encode(sigText));
  return `OPW1.${datB64}.${sigB64}`;
}

/**
 * PBKDF2-SHA256 password hashing (Web Crypto API — zero dependencies).
 * Stored as: pbkdf2$<iterations>$<salt_b64>$<hash_b64>
 */
export async function hashPassword(password) {
  const salt = new Uint8Array(16);
  crypto.getRandomValues(salt);
  const iters = 100000;
  const keyMat = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(String(password)),
    'PBKDF2',
    false,
    ['deriveBits']
  );
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', salt, iterations: iters, hash: 'SHA-256' },
    keyMat,
    256
  );
  return `pbkdf2$${iters}$${bytesToB64(salt)}$${bytesToB64(new Uint8Array(bits))}`;
}

export async function verifyPassword(password, stored) {
  if (!stored || !stored.startsWith('pbkdf2$')) return false;
  const parts = stored.split('$');
  if (parts.length !== 4) return false;
  const iters = Number(parts[1]);
  const salt = b64ToBytes(parts[2]);
  const expected = b64ToBytes(parts[3]);
  const keyMat = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(String(password)),
    'PBKDF2',
    false,
    ['deriveBits']
  );
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', salt, iterations: iters, hash: 'SHA-256' },
    keyMat,
    256
  );
  const actual = new Uint8Array(bits);
  if (actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < actual.length; i++) diff |= actual[i] ^ expected[i];
  return diff === 0;
}
