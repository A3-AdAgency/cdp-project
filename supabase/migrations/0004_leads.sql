CREATE TABLE leads (
  lead_id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES organizations(id),
  email           VARCHAR(255),
  phone           VARCHAR(20),
  first_name      VARCHAR(100),
  last_name       VARCHAR(100),
  company_name    VARCHAR(255),
  lead_status     VARCHAR(50) DEFAULT 'prospect', -- 'prospect'|'qualified'|'customer'|'lost'
  lead_score      INT DEFAULT 0,
  -- CRM sync
  external_id     VARCHAR(255),
  external_system VARCHAR(100),
  synced_at       TIMESTAMPTZ,
  attributes      JSONB,
  created_at      TIMESTAMPTZ DEFAULT NOW(),
  updated_at      TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, email),
  UNIQUE(tenant_id, external_id)
);
CREATE INDEX ON leads(tenant_id, email);
CREATE INDEX ON leads(external_id);
