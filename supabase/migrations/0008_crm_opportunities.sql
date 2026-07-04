CREATE TABLE crm_opportunities (
  opportunity_id    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL,
  lead_id           UUID NOT NULL REFERENCES leads(lead_id),
  conversion_id     UUID REFERENCES conversions(conversion_id),
  hl_opportunity_id VARCHAR(255),
  pipeline_id       VARCHAR(255),
  stage_id          VARCHAR(255),
  deal_stage        VARCHAR(100),  -- 'Lead'|'Qualified'|'Proposal'|'Closed Won'
  deal_status       VARCHAR(50),   -- 'open'|'won'|'lost'
  revenue           NUMERIC(12,2),
  currency          VARCHAR(3) DEFAULT 'BRL',
  closed_at         TIMESTAMPTZ,
  created_at        TIMESTAMPTZ DEFAULT NOW(),
  updated_at        TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON crm_opportunities(lead_id,   deal_status);
CREATE INDEX ON crm_opportunities(tenant_id, deal_status);
