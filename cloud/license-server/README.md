# OpenPisoWiFi License & Operator Credits Server (Cloudflare Workers + D1)

- **1 Credit = 1 Year (365 days)** per device Hardware ID (`OPW-XXXX-XXXX-XXXX`), renewable.
- Signs licenses using **Ed25519** in OpenWrt's native `usign` format so routers verify licenses offline in `<5 ms`.

## One-Time Deployment Setup

```bash
cd cloud/license-server

# 1. Generate Ed25519 keypair (writes common/rootfs/etc/openwifi/license.pub)
node scripts/keygen.mjs

# 2. Log in to Cloudflare
npx wrangler login

# 3. Create D1 database and paste the returned database_id into wrangler.toml
npx wrangler d1 create open-pisowifi-licenses

# 4. Initialize tables in D1
npx wrangler d1 execute open-pisowifi-licenses --remote --file=schema.sql

# 5. Store private signing key + your Super-Admin password as Worker secrets
npx wrangler secret put LICENSE_PRIVATE_KEY
npx wrangler secret put SUPER_ADMIN_KEY

# 6. Deploy Worker
npx wrangler deploy
```

After deploying, set your Worker URL in `common/rootfs/usr/lib/openwifi/license.sh` (`LICENSE_API_URL`) or in `/etc/openwifi/config.json` (`license_api_url`).
