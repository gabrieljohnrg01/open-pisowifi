#!/usr/bin/env node
/**
 * Generate an Ed25519 keypair in OpenWrt `usign` wire format + Cloudflare Worker secret JSON.
 *
 * Usage:
 *   node cloud/license-server/scripts/keygen.mjs
 *
 * Writes:
 *   - common/rootfs/etc/openwifi/license.pub  (public key, safe to commit to GitHub)
 * Prints:
 *   - LICENSE_PRIVATE_KEY value to store in Cloudflare Worker Secrets:
 *       npx wrangler secret put LICENSE_PRIVATE_KEY
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '../../..');
const pubOutPath = path.join(repoRoot, 'common/rootfs/etc/openwifi/license.pub');

const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');

// Extract raw 32-byte Ed25519 public key from SPKI DER (last 32 bytes)
const spkiDer = publicKey.export({ format: 'der', type: 'spki' });
const rawPub = spkiDer.subarray(spkiDer.length - 32);

// Extract PKCS8 DER for Cloudflare Workers crypto.subtle.importKey('pkcs8', ...)
const pkcs8Der = privateKey.export({ format: 'der', type: 'pkcs8' });

// 8-byte key fingerprint (random per keypair, embedded in both .pub and .sig for OpenWrt usign)
const keyId = crypto.randomBytes(8);

// OpenWrt usign pubkey format: "Ed" (2B) + keyId (8B) + rawPub (32B) = 42 bytes base64
const usignPubBin = Buffer.concat([Buffer.from('Ed', 'ascii'), keyId, rawPub]);
const usignPubText = `untrusted comment: OpenPisoWiFi license pubkey\n${usignPubBin.toString('base64')}\n`;

fs.mkdirSync(path.dirname(pubOutPath), { recursive: true });
fs.writeFileSync(pubOutPath, usignPubText, 'utf8');

const workerSecret = JSON.stringify({
  key_id_b64: keyId.toString('base64'),
  pkcs8_b64: pkcs8Der.toString('base64'),
  pub_b64: rawPub.toString('base64'),
});

console.log(`Wrote OpenWrt usign public key to:\n  ${pubOutPath}\n`);
console.log('=== KEEP THIS PRIVATE! Store in Cloudflare Worker secret LICENSE_PRIVATE_KEY ===');
console.log(workerSecret);
console.log('===============================================================================');
