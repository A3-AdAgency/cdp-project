CREATE TABLE touchpoints (
  touchpoint_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL,
  session_id    UUID NOT NULL REFERENCES sessions(session_id),
  visitor_id    UUID REFERENCES visitors(visitor_id),
  lead_id       UUID REFERENCES leads(lead_id),
  channel       VARCHAR(100),  -- 'paid_search'|'paid_social'|'organic'
  source        VARCHAR(100),  -- 'google'|'bing'|'facebook'
  medium        VARCHAR(100),
  campaign      VARCHAR(255),
  gclid         VARCHAR(255),
  msclkid       VARCHAR(255),
  fbclid        VARCHAR(255),
  ad_group_id   VARCHAR(255),
  keyword       VARCHAR(255),
  match_type    VARCHAR(50),
  cost          NUMERIC(12,2),
  currency      VARCHAR(3) DEFAULT 'BRL',
  clicked_at    TIMESTAMPTZ NOT NULL,
  created_at    TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON touchpoints(visitor_id, clicked_at DESC);
CREATE INDEX ON touchpoints(lead_id,    clicked_at DESC);
CREATE INDEX ON touchpoints(gclid)   WHERE gclid   IS NOT NULL;
CREATE INDEX ON touchpoints(msclkid) WHERE msclkid IS NOT NULL;
CREATE INDEX ON touchpoints(fbclid)  WHERE fbclid  IS NOT NULL;

CREATE TABLE conversions (
  conversion_id       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL,
  visitor_id          UUID REFERENCES visitors(visitor_id),
  lead_id             UUID NOT NULL REFERENCES leads(lead_id),
  session_id          UUID REFERENCES sessions(session_id),
  conversion_type     VARCHAR(100) NOT NULL, -- 'form_submission'|'deal_closed'
  revenue             NUMERIC(12,2),
  currency            VARCHAR(3) DEFAULT 'BRL',
  first_touch_channel VARCHAR(100),
  last_touch_channel  VARCHAR(100),
  touch_count         INT,
  form_fields         JSONB,
  occurred_at         TIMESTAMPTZ NOT NULL,
  created_at          TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON conversions(lead_id,    occurred_at DESC);
CREATE INDEX ON conversions(tenant_id,  occurred_at DESC);
