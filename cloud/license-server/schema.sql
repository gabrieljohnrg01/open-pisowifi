-- OpenPisoWiFi Operator Credits & Yearly Licensing Schema (Cloudflare D1 / SQLite)
-- 1 credit = 365 days (1 year) per device Hardware ID (HWID), renewable.

CREATE TABLE IF NOT EXISTS operators (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  email TEXT UNIQUE NOT NULL,
  password_hash TEXT NOT NULL DEFAULT '',
  api_key TEXT UNIQUE NOT NULL,
  credits INTEGER NOT NULL DEFAULT 0 CHECK (credits >= 0),
  active INTEGER NOT NULL DEFAULT 1,
  email_verified INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  role TEXT NOT NULL,
  operator_id TEXT DEFAULT '',
  email TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS verification_codes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  email TEXT NOT NULL,
  purpose TEXT NOT NULL,
  code TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER NOT NULL,
  used INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS credit_ledger (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  operator_id TEXT NOT NULL,
  delta INTEGER NOT NULL,
  balance_after INTEGER NOT NULL,
  reason TEXT NOT NULL,
  ref_hw_id TEXT,
  created_at INTEGER NOT NULL,
  FOREIGN KEY (operator_id) REFERENCES operators(id)
);

CREATE TABLE IF NOT EXISTS credit_orders (
  id TEXT PRIMARY KEY,
  operator_id TEXT NOT NULL,
  credits INTEGER NOT NULL CHECK (credits > 0),
  amount_php INTEGER NOT NULL DEFAULT 0,
  payment_method TEXT NOT NULL,
  reference_no TEXT NOT NULL,
  note TEXT DEFAULT '',
  status TEXT NOT NULL DEFAULT 'pending',
  created_at INTEGER NOT NULL,
  reviewed_at INTEGER DEFAULT 0,
  renew_key TEXT DEFAULT '',
  FOREIGN KEY (operator_id) REFERENCES operators(id)
);

CREATE TABLE IF NOT EXISTS licenses (
  hw_id TEXT PRIMARY KEY,
  operator_id TEXT NOT NULL,
  device_label TEXT DEFAULT '',
  platform TEXT DEFAULT '',
  issued_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  license_payload TEXT NOT NULL,
  license_sig TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active',
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (operator_id) REFERENCES operators(id)
);

CREATE TABLE IF NOT EXISTS license_keys (
  key_code TEXT PRIMARY KEY,
  operator_id TEXT NOT NULL,
  hw_id TEXT DEFAULT '',
  status TEXT NOT NULL DEFAULT 'unused',
  created_at INTEGER NOT NULL,
  activated_at INTEGER DEFAULT 0,
  expires_at INTEGER DEFAULT 0,
  FOREIGN KEY (operator_id) REFERENCES operators(id)
);

CREATE INDEX IF NOT EXISTS idx_keys_operator ON license_keys(operator_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_exp ON sessions(expires_at);
CREATE INDEX IF NOT EXISTS idx_otp_lookup ON verification_codes(email, purpose, used, expires_at DESC);
CREATE INDEX IF NOT EXISTS idx_ledger_operator ON credit_ledger(operator_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_operator ON credit_orders(operator_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_orders_status ON credit_orders(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_licenses_operator ON licenses(operator_id, expires_at DESC);
