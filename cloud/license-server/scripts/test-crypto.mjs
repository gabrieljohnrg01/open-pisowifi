#!/usr/bin/env node
/**
 * Unit test for OpenWrt `usign` Ed25519 signing + verification wire format.
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { buildLicensePayload, signForUsign, packOfflineToken, b64ToBytes } from '../src/crypto.js';

const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
const spkiDer = publicKey.export({ format: 'der', type: 'spki' });
const rawPub = spkiDer.subarray(spkiDer.length - 32);
const pkcs8Der = privateKey.export({ format: 'der', type: 'pkcs8' });
const keyId = crypto.randomBytes(8);

const secretJson = JSON.stringify({
  key_id_b64: keyId.toString('base64'),
  pkcs8_b64: pkcs8Der.toString('base64'),
  pub_b64: rawPub.toString('base64'),
});

const now = Math.floor(Date.now() / 1000);
const expires = now + 365 * 86400;
const payload = buildLicensePayload({
  hwId: 'OPW-A1B2-C3D4-E5F6',
  operatorName: 'Test Operator',
  issuedAt: now,
  expiresAt: expires,
});

assert.ok(payload.includes("PLAN='yearly'"));
assert.ok(payload.includes("HW_ID='OPW-A1B2-C3D4-E5F6'"));
assert.ok(payload.includes(`EXPIRES_AT=${expires}`));

const sigText = await signForUsign(payload, secretJson);
const sigLines = sigText.trim().split('\n');
assert.equal(sigLines.length, 2, 'usign .sig must be 2 lines');
assert.ok(sigLines[0].startsWith('untrusted comment:'));

const sigBin = b64ToBytes(sigLines[1]);
assert.equal(sigBin.length, 74, 'usign .sig payload must be 2 + 8 + 64 = 74 bytes');
assert.equal(String.fromCharCode(sigBin[0], sigBin[1]), 'Ed', 'usign magic must be Ed');
assert.deepEqual(Buffer.from(sigBin.subarray(2, 10)), keyId, 'keyId must match');

const rawSig = Buffer.from(sigBin.subarray(10));
const verified = crypto.verify(null, Buffer.from(payload, 'utf8'), publicKey, rawSig);
assert.equal(verified, true, 'Ed25519 signature must verify against public key');

// Tampered payload must fail verification
const tampered = payload.replace(String(expires), String(expires + 86400));
const badVerify = crypto.verify(null, Buffer.from(tampered, 'utf8'), publicKey, rawSig);
assert.equal(badVerify, false, 'Tampered payload must fail Ed25519 verification');

const offline = packOfflineToken(payload, sigText);
assert.ok(offline.startsWith('OPW1.'), 'Offline token must start with OPW1.');
const parts = offline.split('.');
assert.equal(parts.length, 3, 'Offline token must have 3 dot-separated segments');

console.log('PASS: Ed25519 OpenWrt usign signing, verification, tamper detection, and offline token packing!');
