-- Enable RLS on all tenant-scoped tables
ALTER TABLE visitors            ENABLE ROW LEVEL SECURITY;
ALTER TABLE sessions            ENABLE ROW LEVEL SECURITY;
ALTER TABLE events              ENABLE ROW LEVEL SECURITY;
ALTER TABLE leads               ENABLE ROW LEVEL SECURITY;
ALTER TABLE identity_map        ENABLE ROW LEVEL SECURITY;
ALTER TABLE touchpoints         ENABLE ROW LEVEL SECURITY;
ALTER TABLE conversions         ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm_opportunities   ENABLE ROW LEVEL SECURITY;
ALTER TABLE attribution_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE devices             ENABLE ROW LEVEL SECURITY;

-- Helper: returns TRUE if the calling Supabase auth user is a member of the given org
CREATE OR REPLACE FUNCTION has_tenant_access(p_tenant_id UUID)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM organization_members
    WHERE organization_id = p_tenant_id AND user_id = auth.uid()
  );
END;
$$;

-- Tenant isolation policies (one per table)
CREATE POLICY "visitors_tenant_isolation"            ON visitors            FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "sessions_tenant_isolation"            ON sessions            FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "leads_tenant_isolation"               ON leads               FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "events_tenant_isolation"              ON events              FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "identity_map_tenant_isolation"        ON identity_map        FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "touchpoints_tenant_isolation"         ON touchpoints         FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "conversions_tenant_isolation"         ON conversions         FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "crm_opportunities_tenant_isolation"   ON crm_opportunities   FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "attribution_reports_tenant_isolation" ON attribution_reports FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "devices_tenant_isolation"             ON devices             FOR ALL USING (has_tenant_access(tenant_id));

-- Events are immutable — block UPDATE and DELETE for all non-service-role callers
CREATE POLICY "events_no_update" ON events FOR UPDATE USING (FALSE);
CREATE POLICY "events_no_delete" ON events FOR DELETE USING (FALSE);

-- NOTE: The service role key used by Edge Functions bypasses RLS automatically in Supabase.
-- No additional policy is needed for service role access.
