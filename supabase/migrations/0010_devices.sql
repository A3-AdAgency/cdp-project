CREATE TABLE devices (
  device_id     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES organizations(id),
  visitor_id    UUID NOT NULL REFERENCES visitors(visitor_id),
  fingerprint   TEXT NOT NULL,
  user_agent    TEXT,
  last_seen_at  TIMESTAMPTZ DEFAULT NOW(),
  created_at    TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, fingerprint)
);
CREATE INDEX ON devices(fingerprint);
CREATE INDEX ON devices(visitor_id);
