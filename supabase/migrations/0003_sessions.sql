CREATE TABLE sessions (
  session_id       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  visitor_id       UUID NOT NULL REFERENCES visitors(visitor_id),
  tenant_id        UUID NOT NULL REFERENCES organizations(id),
  started_at       TIMESTAMPTZ DEFAULT NOW(),
  ended_at         TIMESTAMPTZ,
  entry_url        TEXT,
  referrer_url     TEXT,
  -- Ad-tech parameters
  gclid            VARCHAR(255),
  msclkid          VARCHAR(255),
  fbclid           VARCHAR(255),
  utm_source       VARCHAR(255),
  utm_medium       VARCHAR(255),
  utm_campaign     VARCHAR(255),
  utm_term         VARCHAR(255),
  utm_content      VARCHAR(255),
  -- First / Last touch snapshots
  first_touch_data JSONB,
  last_touch_data  JSONB,
  -- Device
  device_type      VARCHAR(50),
  browser_name     VARCHAR(100),
  os_name          VARCHAR(100),
  is_active        BOOLEAN DEFAULT TRUE,
  page_views       INT DEFAULT 0,
  updated_at       TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON sessions(visitor_id, started_at DESC);
CREATE INDEX ON sessions(tenant_id, started_at DESC);
CREATE INDEX ON sessions(gclid)    WHERE gclid    IS NOT NULL;
CREATE INDEX ON sessions(msclkid)  WHERE msclkid  IS NOT NULL;
CREATE INDEX ON sessions(fbclid)   WHERE fbclid   IS NOT NULL;
