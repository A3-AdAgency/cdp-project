CREATE TABLE campaign_daily_costs (
  id            BIGSERIAL PRIMARY KEY,
  tenant_id     UUID NOT NULL,
  date          DATE NOT NULL,
  campaign_id   VARCHAR(255) NOT NULL,
  campaign_name VARCHAR(255),
  ad_group_id   VARCHAR(255),
  keyword       VARCHAR(255),
  match_type    VARCHAR(50),
  impressions   INT DEFAULT 0,
  clicks        INT DEFAULT 0,
  cost          NUMERIC(12,2) NOT NULL,
  currency      VARCHAR(3) DEFAULT 'BRL',
  source        VARCHAR(50),  -- 'google_ads'|'microsoft_ads'
  UNIQUE(tenant_id, date, campaign_id, ad_group_id, keyword)
);
CREATE INDEX ON campaign_daily_costs(tenant_id, date DESC);
CREATE INDEX ON campaign_daily_costs(campaign_id, date DESC);

CREATE TABLE attribution_reports (
  id           BIGSERIAL PRIMARY KEY,
  tenant_id    UUID,
  report_date  DATE NOT NULL,
  model        VARCHAR(50) NOT NULL, -- 'first_touch'|'last_touch'|'linear'
  source       VARCHAR(100),
  campaign_id  VARCHAR(255),
  leads        INT,
  revenue      NUMERIC(12,2),
  ad_spend     NUMERIC(12,2),
  roas         NUMERIC(8,2),
  cpl          NUMERIC(8,2),
  created_at   TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON attribution_reports(tenant_id, report_date DESC);
CREATE INDEX ON attribution_reports(model, report_date DESC);
