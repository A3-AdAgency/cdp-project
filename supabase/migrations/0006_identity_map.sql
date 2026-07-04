CREATE TABLE identity_map (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL,
  visitor_id            UUID NOT NULL REFERENCES visitors(visitor_id),
  lead_id               UUID NOT NULL REFERENCES leads(lead_id),
  identified_at         TIMESTAMPTZ DEFAULT NOW(),
  identification_method VARCHAR(100), -- 'form_submission'|'login'|'api'
  confidence_score      NUMERIC(3,2) DEFAULT 1.0,
  is_primary            BOOLEAN DEFAULT TRUE,
  UNIQUE(tenant_id, visitor_id, lead_id)
);
CREATE INDEX ON identity_map(visitor_id, is_primary);
CREATE INDEX ON identity_map(lead_id);
