CREATE TABLE visitors (
  visitor_id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES organizations(id),
  first_seen_at      TIMESTAMPTZ DEFAULT NOW(),
  last_seen_at       TIMESTAMPTZ DEFAULT NOW(),
  device_fingerprint TEXT,
  ip_address         INET,
  user_agent         TEXT,
  location_country   VARCHAR(2),
  created_at         TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON visitors(tenant_id);
CREATE INDEX ON visitors(device_fingerprint);
