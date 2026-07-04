-- Native PostgreSQL partitioning — no pg_partman dependency.
-- pg_cron handles monthly partition creation automatically.

CREATE TABLE events (
  event_id         UUID NOT NULL,
  occurred_at      TIMESTAMPTZ NOT NULL,
  tenant_id        UUID NOT NULL,
  visitor_id       UUID REFERENCES visitors(visitor_id),
  session_id       UUID NOT NULL REFERENCES sessions(session_id),
  lead_id          UUID REFERENCES leads(lead_id),
  event_type       VARCHAR(100) NOT NULL, -- 'pageview'|'click'|'form_submission'
  event_category   VARCHAR(100),          -- 'engagement'|'conversion'
  event_name       VARCHAR(255) NOT NULL,
  page_url         TEXT,
  event_properties JSONB,
  ip_address       INET,
  PRIMARY KEY (event_id, occurred_at)
) PARTITION BY RANGE (occurred_at);

-- Pre-create current month + 3 future months
DO $$
DECLARE
  i          INT;
  start_date DATE;
  end_date   DATE;
BEGIN
  FOR i IN 0..3 LOOP
    start_date := date_trunc('month', NOW() + (i || ' months')::INTERVAL)::DATE;
    end_date   := date_trunc('month', NOW() + ((i + 1) || ' months')::INTERVAL)::DATE;
    EXECUTE format(
      'CREATE TABLE IF NOT EXISTS %I PARTITION OF events FOR VALUES FROM (%L) TO (%L)',
      'events_' || to_char(start_date, 'YYYY_MM'),
      start_date,
      end_date
    );
  END LOOP;
END;
$$;

-- Function called by pg_cron to pre-create the next month's partition
CREATE OR REPLACE FUNCTION create_next_events_partition()
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  next_start DATE := date_trunc('month', NOW() + INTERVAL '1 month')::DATE;
  next_end   DATE := date_trunc('month', NOW() + INTERVAL '2 months')::DATE;
BEGIN
  EXECUTE format(
    'CREATE TABLE IF NOT EXISTS %I PARTITION OF events FOR VALUES FROM (%L) TO (%L)',
    'events_' || to_char(next_start, 'YYYY_MM'),
    next_start,
    next_end
  );
END;
$$;

-- Run on the 25th of every month — ensures next month's partition exists in advance
SELECT cron.schedule(
  'create-events-partition',
  '0 0 25 * *',
  $$ SELECT create_next_events_partition(); $$
);

CREATE INDEX ON events(visitor_id,  occurred_at DESC);
CREATE INDEX ON events(session_id,  occurred_at DESC);
CREATE INDEX ON events(tenant_id,   visitor_id, occurred_at DESC);
CREATE INDEX ON events(tenant_id,   visitor_id, occurred_at DESC) WHERE event_category = 'conversion';
CREATE INDEX ON events USING GIN (event_properties);
