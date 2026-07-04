# CDP Attribution Engine — Implementation Plan

**Date**: 2026-03-21
**Stack**: Next.js 15 App Router · Supabase · Vercel · Tailwind CSS · shadcn/ui
**Goal**: 100/100 Core Web Vitals + 100% Attribution Accuracy across Google, Bing & Meta

---

## Overview

Build a proprietary multi-tenant Customer Data Platform (CDP) for chiropractic clinics. The system tracks every user touchpoint from ad click (gclid / msclkid / fbclid) through to CRM conversion in HighLevel, with server-side fan-out that bypasses ad blockers and iOS privacy restrictions. Supabase is the primary Source of Truth until HighLevel is live.

---

## Current State Analysis

- Project directory contains only `CDP_Blueprint.md` — no code exists.
- No Next.js project, no Supabase project, no deployed infrastructure.
- Blueprint is a complete technical specification: schema DDL, edge function code, attribution SQL, and E2E data flow all defined.

---

## Desired End State

A deployed system where:
1. A clinic's landing page assigns a `visitor_id` on first load (server cookie + localStorage).
2. All ad-tech parameters (gclid, msclkid, fbclid, UTMs) are captured client-side and persisted to Supabase on session start.
3. On form submission, a server-side Edge Function fans out conversions to Google Ads API, Microsoft Ads Offline API, Meta CAPI, and HighLevel simultaneously.
4. Attribution reports (first-touch, last-touch, linear) are computed daily by `pg_cron` and surfaced in a dashboard.
5. Multi-tenant RLS ensures clinic A never reads clinic B's data.

### Verification:
- Lighthouse score ≥ 100 on all four categories for the landing page.
- `gclid` round-trips: ad click → DB session → Google Ads Conversion API upload confirmed with no `partial_failure_errors`.
- Dashboard shows ROAS and CPL per campaign, filterable by tenant.

---

## What We Are NOT Doing

- **No self-service clinic signup** — tenants are manually provisioned in `organizations`.
- **No FingerprintJS Pro** in Phase 1 — OSS version only, but Pro-ready architecture.
- **No BullMQ / Redis** — Supabase Edge Function retry handles reliability for MVP.
- **No GHL CRM setup** — HighLevel integration is wired but the CRM itself is out of scope for Phase 1 delivery.
- **No paid ad cost import** — `campaign_daily_costs` table is created but the Google/Bing Ads cost-pull job is a post-Phase-1 task.
- **No Linear / Position-Based attribution models** in Phase 1 dashboard — first-touch, last-touch, and CPA by channel only.

---

## Phase 1: Foundation & Database Schema

### Overview
Create the Supabase project, run all migrations, enable RLS, and install `pg_cron`. After this phase the database is fully operational and is the source of truth.

### Changes Required

#### 1. Supabase Project Bootstrap
- Create a new Supabase project (free tier is sufficient for MVP).
- Enable extensions: `pg_cron`, `pgcrypto`, `pg_partman` (for events partitioning).
- Copy `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` to a local `.env.local`.

#### 2. Migration Files
**Directory**: `supabase/migrations/`

Create migrations in this order (each is a `.sql` file):

**`0001_organizations.sql`**
```sql
CREATE TABLE organizations (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name         VARCHAR(255) NOT NULL,
  slug         VARCHAR(100) NOT NULL UNIQUE,
  plan         VARCHAR(50)  DEFAULT 'starter',
  created_at   TIMESTAMPTZ  DEFAULT NOW(),
  updated_at   TIMESTAMPTZ  DEFAULT NOW()
);

CREATE TABLE organization_members (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  user_id         UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role            VARCHAR(50) DEFAULT 'member', -- 'owner' | 'admin' | 'member'
  created_at      TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(organization_id, user_id)
);
CREATE INDEX ON organization_members(user_id);
```

**`0002_visitors.sql`**
```sql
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
```

**`0003_sessions.sql`**
```sql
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
```

**`0004_leads.sql`**
```sql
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
```

**`0005_events.sql`**
```sql
-- Enable pg_partman (requires Supabase Dashboard → Database → Extensions → pg_partman)
CREATE EXTENSION IF NOT EXISTS pg_partman SCHEMA partman;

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

-- Hand pg_partman control of the events table.
-- premake: 3 → always keeps 3 future months pre-created.
-- retention: '12 months' → auto-drops partitions older than 12 months.
--   Remove retention + retention_keep_table if you want to keep historical data forever.
SELECT partman.create_parent(
  p_parent_table   => 'public.events',
  p_control        => 'occurred_at',
  p_type           => 'native',       -- native PostgreSQL partitioning
  p_interval       => '1 month',
  p_premake        => 3,              -- pre-creates Jan, Feb, Mar ahead of current month
  p_start_partition => to_char(date_trunc('month', NOW()), 'YYYY-MM-DD')
);

-- Set retention policy (adjust or remove as needed)
UPDATE partman.part_config
SET    retention              = '12 months',
       retention_keep_table   = FALSE,   -- actually DROP old partitions
       infinite_time_partitions = TRUE   -- never stop auto-creating future ones
WHERE  parent_table = 'public.events';

-- pg_partman needs its background worker to run the maintenance job.
-- In Supabase, trigger it via pg_cron instead:
SELECT cron.schedule(
  'partman-maintenance',
  '0 1 * * *',   -- daily at 1 AM UTC
  $$ CALL partman.run_maintenance_proc(); $$
);

CREATE INDEX ON events USING BRIN (occurred_at) WITH (pages_per_range = 128);
CREATE INDEX ON events(visitor_id, occurred_at DESC);
CREATE INDEX ON events(session_id, occurred_at DESC);
CREATE INDEX ON events(tenant_id, visitor_id, occurred_at DESC);
CREATE INDEX ON events(tenant_id, visitor_id, occurred_at DESC) WHERE event_category = 'conversion';
CREATE INDEX ON events USING GIN (event_properties);
```

> **pg_partman notes:**
> - `premake = 3` means at any point in time the next 3 monthly partitions already exist — no manual work ever needed.
> - The `partman-maintenance` pg_cron job runs daily and handles both creation of future partitions and (optionally) dropping old ones.
> - To verify: `SELECT partition_tablename, partition_range FROM partman.show_partitions('public.events')` — should list current month + 3 ahead.
> - `DATE_TRUNC('month', occurred_at)` was removed from the partition key — pg_partman requires the raw column, not a function expression, for native partitioning.

**`0006_identity_map.sql`**
```sql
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
```

**`0007_touchpoints_conversions.sql`**
```sql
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
```

**`0008_crm_opportunities.sql`**
```sql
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
```

**`0009_campaign_costs_reports.sql`**
```sql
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
```

**`0010_devices.sql`**
```sql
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
```

#### 3. Row-Level Security

**`0011_rls.sql`**
```sql
-- Enable RLS
ALTER TABLE visitors           ENABLE ROW LEVEL SECURITY;
ALTER TABLE sessions           ENABLE ROW LEVEL SECURITY;
ALTER TABLE events             ENABLE ROW LEVEL SECURITY;
ALTER TABLE leads              ENABLE ROW LEVEL SECURITY;
ALTER TABLE identity_map       ENABLE ROW LEVEL SECURITY;
ALTER TABLE touchpoints        ENABLE ROW LEVEL SECURITY;
ALTER TABLE conversions        ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm_opportunities  ENABLE ROW LEVEL SECURITY;
ALTER TABLE attribution_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE devices            ENABLE ROW LEVEL SECURITY;

-- Tenant access helper
CREATE OR REPLACE FUNCTION has_tenant_access(p_tenant_id UUID)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM organization_members
    WHERE organization_id = p_tenant_id AND user_id = auth.uid()
  );
END;
$$;

-- Policies (same pattern repeated per table)
CREATE POLICY "visitors_tenant_isolation"    ON visitors    FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "sessions_tenant_isolation"    ON sessions    FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "leads_tenant_isolation"       ON leads       FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "events_tenant_isolation"      ON events      FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "touchpoints_tenant_isolation" ON touchpoints FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "conversions_tenant_isolation" ON conversions FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "crm_opportunities_tenant_isolation" ON crm_opportunities FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "attribution_reports_tenant_isolation" ON attribution_reports FOR ALL USING (has_tenant_access(tenant_id));
CREATE POLICY "devices_tenant_isolation"     ON devices     FOR ALL USING (has_tenant_access(tenant_id));

-- Events are immutable — block UPDATE and DELETE for non-service-role
CREATE POLICY "events_no_update" ON events FOR UPDATE USING (FALSE);
CREATE POLICY "events_no_delete" ON events FOR DELETE USING (FALSE);

-- Service role bypasses RLS (used by Edge Functions)
-- No action needed — service role key bypasses RLS by default in Supabase.
```

#### 4. pg_cron Extension

Enable in Supabase Dashboard → Database → Extensions → `pg_cron`.

### Success Criteria

#### Automated Verification:
- [ ] All migrations apply in sequence: run each `.sql` file in Supabase SQL editor or via `supabase db push`
- [ ] `SELECT * FROM information_schema.tables WHERE table_schema = 'public'` returns all 12 tables
- [ ] `SELECT policyname FROM pg_policies` returns all 11 RLS policies
- [ ] `SELECT * FROM cron.job` returns scheduled jobs (after Phase 6)
- [ ] `SELECT partition_tablename FROM partman.show_partitions('public.events')` returns current month + at least 3 future partitions

#### Manual Verification:
- [ ] Create a test organization row; confirm a user NOT in `organization_members` for that org gets 0 rows back when querying `visitors` with that `tenant_id`

---

## Phase 2: Next.js Project Scaffolding

### Overview
Initialize the Next.js 15 App Router project, configure Tailwind + shadcn/ui, set up Supabase clients (server-side and client-side), and define the folder structure that all future phases build into.

### Changes Required

#### 1. Project Init

```bash
pnpm create next-app@latest cdp-app \
  --typescript \
  --tailwind \
  --eslint \
  --app \
  --src-dir \
  --import-alias "@/*"
cd cdp-app
pnpm add @supabase/supabase-js @supabase/ssr
pnpm dlx shadcn@latest init
```

shadcn/ui init answers:
- Style: **Default**
- Base color: **Slate**
- CSS variables: **Yes**

#### 2. Folder Structure

```
cdp-app/
├── src/
│   ├── app/
│   │   ├── (dashboard)/        ← dashboard layout group
│   │   │   ├── layout.tsx
│   │   │   ├── page.tsx        ← /dashboard redirect
│   │   │   ├── attribution/
│   │   │   │   └── page.tsx
│   │   │   ├── leads/
│   │   │   │   └── page.tsx
│   │   │   └── settings/
│   │   │       └── page.tsx
│   │   ├── (site)/             ← public landing pages
│   │   │   ├── layout.tsx
│   │   │   └── [slug]/
│   │   │       └── page.tsx    ← per-clinic landing page
│   │   ├── api/
│   │   │   ├── session-start/
│   │   │   │   └── route.ts
│   │   │   ├── track/
│   │   │   │   └── route.ts
│   │   │   └── track-conversion/
│   │   │       └── route.ts
│   │   ├── webhooks/
│   │   │   └── ghl/
│   │   │       └── route.ts
│   │   └── layout.tsx          ← root layout
│   ├── components/
│   │   ├── ui/                 ← shadcn/ui auto-generated
│   │   ├── tracking/
│   │   │   └── TrackingScript.tsx
│   │   └── dashboard/
│   │       ├── Sidebar.tsx
│   │       ├── AttributionTable.tsx
│   │       └── LeadsTable.tsx
│   ├── lib/
│   │   ├── supabase/
│   │   │   ├── server.ts       ← createServerClient (SSR)
│   │   │   └── client.ts       ← createBrowserClient
│   │   ├── tracking/
│   │   │   ├── fingerprint.ts  ← FingerprintJS wrapper
│   │   │   └── params.ts       ← URL param extraction utils
│   │   └── utils.ts
│   ├── types/
│   │   └── database.ts         ← Supabase-generated types
│   └── middleware.ts            ← visitor_id cookie injection
├── supabase/
│   ├── migrations/             ← Phase 1 SQL files
│   └── functions/
│       └── track-conversion/
│           └── index.ts        ← Phase 5 Deno Edge Function
├── .env.local
└── next.config.ts
```

#### 3. Environment Variables

**`.env.local`**
```bash
# Supabase
NEXT_PUBLIC_SUPABASE_URL=https://xxxx.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=eyJxxx
SUPABASE_SERVICE_ROLE_KEY=eyJxxx

# Google Ads
GOOGLE_ADS_CUSTOMER_ID=
GOOGLE_ADS_TOKEN=

# Microsoft Ads
MSFT_ADS_CUSTOMER_ID=
MSFT_ADS_TOKEN=

# Meta CAPI
META_PIXEL_ID=
META_PAGE_ACCESS_TOKEN=

# HighLevel
GHL_API_KEY=
GHL_LOCATION_ID=
GHL_WEBHOOK_SECRET=
```

#### 4. Supabase Client Helpers

**`src/lib/supabase/server.ts`**
```typescript
import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import type { Database } from '@/types/database';

export function createClient() {
  const cookieStore = cookies();
  return createServerClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll: () => cookieStore.getAll(),
        setAll: (cookiesToSet) => {
          cookiesToSet.forEach(({ name, value, options }) =>
            cookieStore.set(name, value, options)
          );
        },
      },
    }
  );
}

export function createServiceClient() {
  return createServerClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.SUPABASE_SERVICE_ROLE_KEY!,
    { cookies: { getAll: () => [], setAll: () => {} } }
  );
}
```

**`src/lib/supabase/client.ts`**
```typescript
import { createBrowserClient } from '@supabase/ssr';
import type { Database } from '@/types/database';

export function createClient() {
  return createBrowserClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
  );
}
```

#### 5. Middleware (Visitor ID Cookie)

**`src/middleware.ts`**
```typescript
import { NextRequest, NextResponse } from 'next/server';
import { createServerClient } from '@supabase/ssr';

export async function middleware(request: NextRequest) {
  const response = NextResponse.next();

  // Inject visitor_id cookie if missing (server-authoritative)
  if (!request.cookies.get('__cdp_vid')) {
    const visitorId = crypto.randomUUID();
    response.cookies.set('__cdp_vid', visitorId, {
      httpOnly: true,
      secure: true,
      sameSite: 'lax',
      maxAge: 60 * 60 * 24 * 365, // 1 year
      path: '/',
    });
  }

  return response;
}

export const config = {
  matcher: ['/((?!api|_next/static|_next/image|favicon.ico).*)'],
};
```

#### 6. next.config.ts

```typescript
import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  experimental: {
    // Enable React 19 partial prerendering for 100/100 Core Web Vitals
    ppr: true,
  },
  // Security headers
  async headers() {
    return [
      {
        source: '/(.*)',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
        ],
      },
    ];
  },
};

export default nextConfig;
```

### Success Criteria

#### Automated Verification:
- [ ] `pnpm build` completes with 0 errors and 0 TypeScript errors
- [ ] `pnpm lint` returns no errors
- [ ] `pnpm dev` starts without error; `localhost:3000` responds 200
- [ ] Middleware runs: visiting any page sets `__cdp_vid` cookie in browser dev tools

#### Manual Verification:
- [ ] Lighthouse run on `localhost:3000` shows Performance ≥ 90 (before content; full 100 is Phase 3+)
- [ ] Supabase client connects: add a test query to the root page and confirm data returns

---

## Phase 3: Client-Side Tracking Layer

### Overview
Implement the JS tracking snippet as a Next.js `<Script>` component loaded with `strategy="afterInteractive"` to avoid blocking LCP. Handles visitor ID, FingerprintJS device fingerprinting, ad-tech parameter capture, first/last touch storage, 90-day click ID expiry, and form hidden field injection.

### Changes Required

#### 1. FingerprintJS Installation

```bash
pnpm add @fingerprintjs/fingerprintjs
```

**`src/lib/tracking/fingerprint.ts`**
```typescript
import FingerprintJS from '@fingerprintjs/fingerprintjs';

let cachedFingerprint: string | null = null;

export async function getDeviceFingerprint(): Promise<string> {
  if (cachedFingerprint) return cachedFingerprint;
  const fp = await FingerprintJS.load();
  const result = await fp.get();
  cachedFingerprint = result.visitorId;
  return result.visitorId;
}
```

> **Pro-Ready Note**: To upgrade to FingerprintJS Pro, replace the import with `@fingerprintjs/fingerprintjs-pro` and add a `apiKey` to `FingerprintJS.load({ apiKey: '...' })`. No other code changes needed.

#### 2. URL Parameter Extraction Utility

**`src/lib/tracking/params.ts`**
```typescript
export interface AdParams {
  gclid:        string | null;
  msclkid:      string | null;
  fbclid:       string | null;
  utm_source:   string | null;
  utm_medium:   string | null;
  utm_campaign: string | null;
  utm_term:     string | null;
  utm_content:  string | null;
  capturedAt:   string;
  pageUrl:      string;
}

export function extractAdParams(): AdParams {
  const p = new URLSearchParams(window.location.search);
  return {
    gclid:        p.get('gclid'),
    msclkid:      p.get('msclkid'),
    fbclid:       p.get('fbclid'),
    utm_source:   p.get('utm_source'),
    utm_medium:   p.get('utm_medium'),
    utm_campaign: p.get('utm_campaign'),
    utm_term:     p.get('utm_term'),
    utm_content:  p.get('utm_content'),
    capturedAt:   new Date().toISOString(),
    pageUrl:      window.location.href,
  };
}

export function hasAdParam(params: AdParams): boolean {
  return !!(params.gclid || params.msclkid || params.fbclid ||
            params.utm_source || params.utm_medium || params.utm_campaign);
}

// Store a click ID with 90-day expiry
export function storeClickId(key: 'gclid' | 'msclkid' | 'fbclid', value: string) {
  const expiry = new Date();
  expiry.setDate(expiry.getDate() + 90);
  localStorage.setItem(`cdp_${key}`, JSON.stringify({
    value,
    expiresAt: expiry.toISOString(),
  }));
}

export function getClickId(key: 'gclid' | 'msclkid' | 'fbclid'): string | null {
  const raw = localStorage.getItem(`cdp_${key}`);
  if (!raw) return null;
  const data = JSON.parse(raw);
  if (new Date() > new Date(data.expiresAt)) {
    localStorage.removeItem(`cdp_${key}`);
    return null;
  }
  return data.value;
}
```

#### 3. Tracking Script Component

**`src/components/tracking/TrackingScript.tsx`**
```typescript
'use client';

import Script from 'next/script';

// Inline script string — runs before React hydration, after interactive
const TRACKING_SCRIPT = `
(function() {
  'use strict';
  try {
    // 1. Read visitor_id from HttpOnly cookie mirror in localStorage
    var vid = localStorage.getItem('cdp_visitor_id');
    if (!vid) {
      // Fallback: generate client-side, server will confirm via session-start
      vid = crypto.randomUUID();
      localStorage.setItem('cdp_visitor_id', vid);
    }

    // 2. Extract ad params from URL
    var p = new URLSearchParams(window.location.search);
    var params = {
      gclid:        p.get('gclid'),
      msclkid:      p.get('msclkid'),
      fbclid:       p.get('fbclid'),
      utm_source:   p.get('utm_source'),
      utm_medium:   p.get('utm_medium'),
      utm_campaign: p.get('utm_campaign'),
      utm_term:     p.get('utm_term'),
      utm_content:  p.get('utm_content'),
      capturedAt:   new Date().toISOString(),
      pageUrl:      window.location.href
    };

    var hasAd = params.gclid || params.msclkid || params.fbclid ||
                params.utm_source || params.utm_medium;

    if (hasAd) {
      // 3. First-touch: write only once per visitor
      if (!localStorage.getItem('cdp_first_touch')) {
        localStorage.setItem('cdp_first_touch', JSON.stringify(params));
      }
      // 4. Last-touch: always overwrite
      localStorage.setItem('cdp_last_touch', JSON.stringify(params));

      // 5. Store click IDs with 90-day expiry
      ['gclid','msclkid','fbclid'].forEach(function(k) {
        if (params[k]) {
          var exp = new Date();
          exp.setDate(exp.getDate() + 90);
          localStorage.setItem('cdp_' + k, JSON.stringify({
            value: params[k], expiresAt: exp.toISOString()
          }));
        }
      });
    }

    // 6. Fire session-start (async, non-blocking)
    var sessionKey = 'cdp_session_id';
    var existingSession = sessionStorage.getItem(sessionKey);
    if (!existingSession) {
      var payload = {
        visitor_id:  vid,
        entry_url:   window.location.href,
        referrer:    document.referrer,
        fingerprint: null, // filled async by FingerprintJS below
        params:      params
      };
      fetch('/api/session-start', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
        keepalive: true
      }).then(function(r) { return r.json(); })
        .then(function(d) {
          if (d.session_id) sessionStorage.setItem(sessionKey, d.session_id);
          if (d.visitor_id) localStorage.setItem('cdp_visitor_id', d.visitor_id);
        });
    }

    // 7. Form hidden field injection
    document.addEventListener('DOMContentLoaded', function() {
      var ft = JSON.parse(localStorage.getItem('cdp_first_touch') || '{}');
      var lt = JSON.parse(localStorage.getItem('cdp_last_touch')  || '{}');
      var inject = Object.assign({}, ft, lt, { visitor_id: vid });
      document.querySelectorAll('form').forEach(function(form) {
        form.addEventListener('submit', function() {
          Object.entries(inject).forEach(function(entry) {
            var k = entry[0], v = entry[1];
            if (!v || form.querySelector('[name="' + k + '"]')) return;
            var input = document.createElement('input');
            input.type  = 'hidden';
            input.name  = k;
            input.value = v;
            form.appendChild(input);
          });
        });
      });
    });

  } catch(e) { /* tracking must never break the page */ }
})();
`;

export function TrackingScript() {
  return (
    <Script
      id="cdp-tracking"
      strategy="afterInteractive"
      dangerouslySetInnerHTML={{ __html: TRACKING_SCRIPT }}
    />
  );
}
```

#### 4. Add to Root Layout

**`src/app/layout.tsx`** (add `<TrackingScript />` inside `<body>`):
```typescript
import { TrackingScript } from '@/components/tracking/TrackingScript';

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>
        {children}
        <TrackingScript />
      </body>
    </html>
  );
}
```

### Success Criteria

#### Automated Verification:
- [ ] `pnpm build` still passes with 0 errors
- [ ] `pnpm lint` passes (no unsafe `dangerouslySetInnerHTML` warnings in ESLint config for this component)

#### Manual Verification:
- [ ] Visit `localhost:3000?gclid=TEST123&utm_source=google&utm_medium=cpc`
- [ ] Open DevTools → Application → localStorage: confirm `cdp_first_touch`, `cdp_last_touch`, `cdp_gclid` are all set
- [ ] Confirm `cdp_gclid` expires 90 days from now
- [ ] Confirm `sessionStorage.cdp_session_id` is populated (after Phase 4 API is live)
- [ ] Lighthouse Performance: script loading with `afterInteractive` must not impact LCP score

---

## Phase 4: Server-Side API Routes

### Overview
Three Next.js Edge API routes that act as first-party tracking endpoints (same domain — not blockable by ad blockers). All run on Vercel's Edge Runtime for sub-10ms TTFB.

### Changes Required

#### 1. `/api/session-start` — Visitor & Session Creation

**`src/app/api/session-start/route.ts`**
```typescript
import { NextRequest, NextResponse } from 'next/server';
import { createServiceClient } from '@/lib/supabase/server';
import { UAParser } from 'ua-parser-js';

export const runtime = 'edge';

export async function POST(request: NextRequest) {
  const body = await request.json();
  const { visitor_id: clientVid, entry_url, referrer, fingerprint, params } = body;

  const supabase = createServiceClient();
  const ip = request.headers.get('x-forwarded-for')?.split(',')[0] ?? null;
  const ua = request.headers.get('user-agent') ?? '';
  const parser = new UAParser(ua);

  // 1. Resolve visitor_id from HttpOnly cookie (authoritative)
  const cookieVid = request.cookies.get('__cdp_vid')?.value;
  let visitorId = cookieVid ?? clientVid;

  // 2. Try fingerprint recovery if no cookie
  if (!cookieVid && fingerprint) {
    const { data: device } = await supabase
      .from('devices')
      .select('visitor_id')
      .eq('fingerprint', fingerprint)
      .gt('last_seen_at', new Date(Date.now() - 30 * 86400 * 1000).toISOString())
      .single();
    if (device) visitorId = device.visitor_id;
  }

  // 3. Upsert visitor
  // NOTE: tenant_id must be resolved from the request domain or a slug param.
  // For MVP, pass tenant_id in the request body (set by the clinic's landing page).
  const tenantId: string = body.tenant_id;

  const { data: visitor } = await supabase
    .from('visitors')
    .upsert({
      visitor_id:         visitorId,
      tenant_id:          tenantId,
      device_fingerprint: fingerprint,
      ip_address:         ip,
      user_agent:         ua,
      last_seen_at:       new Date().toISOString(),
    }, { onConflict: 'visitor_id' })
    .select('visitor_id')
    .single();

  // 4. Upsert device fingerprint
  if (fingerprint && visitor) {
    await supabase.from('devices').upsert({
      tenant_id:    tenantId,
      visitor_id:   visitor.visitor_id,
      fingerprint,
      user_agent:   ua,
      last_seen_at: new Date().toISOString(),
    }, { onConflict: 'tenant_id, fingerprint' });
  }

  // 5. Create session
  const { data: session } = await supabase
    .from('sessions')
    .insert({
      visitor_id:       visitor?.visitor_id ?? visitorId,
      tenant_id:        tenantId,
      entry_url,
      referrer_url:     referrer,
      gclid:            params?.gclid,
      msclkid:          params?.msclkid,
      fbclid:           params?.fbclid,
      utm_source:       params?.utm_source,
      utm_medium:       params?.utm_medium,
      utm_campaign:     params?.utm_campaign,
      utm_term:         params?.utm_term,
      utm_content:      params?.utm_content,
      first_touch_data: params?.gclid || params?.utm_source ? params : null,
      device_type:      parser.getDevice().type ?? 'desktop',
      browser_name:     parser.getBrowser().name,
      os_name:          parser.getOS().name,
    })
    .select('session_id')
    .single();

  // 6. Create touchpoint if any ad param exists
  if (params?.gclid || params?.msclkid || params?.fbclid) {
    const channel = params.gclid ? 'paid_search' : params.fbclid ? 'paid_social' : 'paid_search';
    const source  = params.gclid ? 'google' : params.fbclid ? 'facebook' : 'bing';
    await supabase.from('touchpoints').insert({
      tenant_id:  tenantId,
      session_id: session?.session_id,
      visitor_id: visitor?.visitor_id ?? visitorId,
      channel,
      source,
      medium:     params.utm_medium,
      campaign:   params.utm_campaign,
      gclid:      params.gclid,
      msclkid:    params.msclkid,
      fbclid:     params.fbclid,
      keyword:    params.utm_term,
      clicked_at: new Date().toISOString(),
    });
  }

  const res = NextResponse.json({
    visitor_id: visitor?.visitor_id ?? visitorId,
    session_id: session?.session_id,
  });

  // Re-set cookie to refresh the 1-year expiry on each visit (ITP mitigation)
  res.cookies.set('__cdp_vid', visitor?.visitor_id ?? visitorId, {
    httpOnly: true,
    secure:   true,
    sameSite: 'lax',
    maxAge:   60 * 60 * 24 * 365,
    path:     '/',
  });

  return res;
}
```

#### 2. `/api/track` — Generic Event Tracking

**`src/app/api/track/route.ts`**
```typescript
import { NextRequest, NextResponse } from 'next/server';
import { createServiceClient } from '@/lib/supabase/server';

export const runtime = 'edge';

export async function POST(request: NextRequest) {
  const body = await request.json();
  const { visitor_id, session_id, tenant_id, event_type, event_name, event_category, page_url, properties } = body;

  const supabase = createServiceClient();
  const ip = request.headers.get('x-forwarded-for')?.split(',')[0] ?? null;

  await supabase.from('events').insert({
    event_id:         crypto.randomUUID(),
    occurred_at:      new Date().toISOString(),
    tenant_id,
    visitor_id,
    session_id,
    event_type,
    event_name,
    event_category,
    page_url,
    event_properties: properties ?? {},
    ip_address:       ip,
  });

  // Increment session page_views for pageview events
  if (event_type === 'pageview') {
    await supabase.rpc('increment_session_pageviews', { p_session_id: session_id });
  }

  return NextResponse.json({ ok: true });
}
```

Add the RPC function to Supabase:
```sql
CREATE OR REPLACE FUNCTION increment_session_pageviews(p_session_id UUID)
RETURNS void LANGUAGE sql AS $$
  UPDATE sessions SET page_views = page_views + 1, updated_at = NOW()
  WHERE session_id = p_session_id;
$$;
```

#### 3. `/api/track-conversion` — Conversion Fan-Out Gateway

**`src/app/api/track-conversion/route.ts`**
```typescript
import { NextRequest, NextResponse } from 'next/server';
import { createServiceClient } from '@/lib/supabase/server';

export const runtime = 'edge';

export async function POST(request: NextRequest) {
  const body = await request.json();
  const {
    visitor_id, session_id, tenant_id,
    email, phone, first_name, last_name,
    event_name, event_value, currency = 'BRL',
    gclid, msclkid, fbclid,
    utm_source, utm_medium, utm_campaign, utm_term, utm_content,
    form_fields,
  } = body;

  const supabase = createServiceClient();

  // 1. Upsert lead
  const { data: lead } = await supabase
    .from('leads')
    .upsert({
      tenant_id,
      email,
      phone,
      first_name,
      last_name,
    }, { onConflict: 'tenant_id, email' })
    .select('lead_id')
    .single();

  if (!lead) return NextResponse.json({ error: 'Lead upsert failed' }, { status: 500 });

  // 2. Identity stitching: link visitor → lead
  await supabase.from('identity_map').upsert({
    tenant_id,
    visitor_id,
    lead_id:                lead.lead_id,
    identification_method:  'form_submission',
    confidence_score:       1.0,
  }, { onConflict: 'tenant_id, visitor_id, lead_id' });

  // 3. Backfill events with lead_id
  await supabase
    .from('events')
    .update({ lead_id: lead.lead_id })
    .eq('visitor_id', visitor_id)
    .is('lead_id', null);

  // 4. Record conversion
  const { data: conversion } = await supabase
    .from('conversions')
    .insert({
      tenant_id,
      visitor_id,
      lead_id:   lead.lead_id,
      session_id,
      conversion_type: event_name,
      revenue:         event_value,
      currency,
      form_fields,
      occurred_at: new Date().toISOString(),
    })
    .select('conversion_id')
    .single();

  // 5. Delegate fan-out to Supabase Edge Function (async, non-blocking)
  const fanOutPayload = {
    gclid, msclkid, fbclid,
    email, phone,
    visitor_id,
    event_name,
    event_value,
    currency,
    conversion_id: conversion?.conversion_id,
    tenant_id,
  };

  // Fire-and-forget to edge function
  fetch(`${process.env.NEXT_PUBLIC_SUPABASE_URL}/functions/v1/track-conversion`, {
    method:  'POST',
    headers: {
      'Content-Type':  'application/json',
      'Authorization': `Bearer ${process.env.SUPABASE_SERVICE_ROLE_KEY}`,
    },
    body: JSON.stringify(fanOutPayload),
  });

  return NextResponse.json({ ok: true, lead_id: lead.lead_id, conversion_id: conversion?.conversion_id });
}
```

#### 4. `/webhooks/ghl` — HighLevel Webhook Handler

**`src/app/webhooks/ghl/route.ts`**
```typescript
import { NextRequest, NextResponse } from 'next/server';
import { createHmac } from 'node:crypto';
import { createServiceClient } from '@/lib/supabase/server';

export const runtime = 'nodejs'; // node:crypto not available on Edge

function verifySignature(body: string, sig: string, secret: string): boolean {
  const hash = createHmac('sha256', secret).update(body).digest('hex');
  return hash === sig;
}

export async function POST(request: NextRequest) {
  const rawBody = await request.text();
  const sig = request.headers.get('x-ghl-signature') ?? '';

  if (!verifySignature(rawBody, sig, process.env.GHL_WEBHOOK_SECRET!)) {
    return new NextResponse('Unauthorized', { status: 401 });
  }

  const { contact, type } = JSON.parse(rawBody);
  const supabase = createServiceClient();

  if (type === 'contact.new' || type === 'contact.updated') {
    await supabase.from('leads').upsert({
      email:           contact.email,
      phone:           contact.phone,
      first_name:      contact.firstName,
      last_name:       contact.lastName,
      external_id:     contact.id,
      external_system: 'highlevel',
      synced_at:       new Date().toISOString(),
    }, { onConflict: 'external_id' });
  }

  if (type === 'opportunity.statusChanged') {
    const { opportunity } = JSON.parse(rawBody);
    await supabase.from('crm_opportunities').upsert({
      hl_opportunity_id: opportunity.id,
      deal_stage:        opportunity.stage?.name,
      deal_status:       opportunity.status === 'won' ? 'won' : opportunity.status === 'lost' ? 'lost' : 'open',
      revenue:           opportunity.monetaryValue,
      closed_at:         opportunity.status !== 'open' ? new Date().toISOString() : null,
      updated_at:        new Date().toISOString(),
    }, { onConflict: 'hl_opportunity_id' });
  }

  return new NextResponse('OK');
}
```

### Success Criteria

#### Automated Verification:
- [ ] `pnpm build` passes
- [ ] `curl -X POST localhost:3000/api/session-start -H "Content-Type: application/json" -d '{"visitor_id":"test","entry_url":"http://localhost","params":{"gclid":"TEST123"},"tenant_id":"<valid_uuid>"}'` returns `{"visitor_id":"...","session_id":"..."}`
- [ ] Supabase Table Editor: confirm a row appears in `sessions` with `gclid = 'TEST123'`
- [ ] Supabase Table Editor: confirm a row appears in `touchpoints` with `source = 'google'`

#### Manual Verification:
- [ ] Visit `localhost:3000?gclid=LIVE_TEST&utm_source=google`; confirm session-start fires in Network tab (status 200)
- [ ] Verify `__cdp_vid` cookie is refreshed (new `Max-Age`) on each visit

---

## Phase 5: Supabase Edge Functions & Fan-Out

### Overview
The Deno-based `track-conversion` Edge Function receives the fan-out payload from the Next.js API route and simultaneously calls Google Ads Conversion API, Microsoft Ads Offline Conversion API, Meta Conversions API, and HighLevel Contact API. Uses `Promise.allSettled` for resilience — one failure does not block the others.

### Changes Required

#### 1. Supabase Edge Function

**`supabase/functions/track-conversion/index.ts`**
```typescript
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

interface FanOutPayload {
  event_name:    string;
  event_value:   number;
  currency:      string;
  conversion_id: string;
  visitor_id:    string;
  tenant_id:     string;
  gclid?:        string;
  msclkid?:      string;
  fbclid?:       string;
  email?:        string;
  phone?:        string;
}

serve(async (req: Request) => {
  const payload: FanOutPayload = await req.json();
  const tasks: Promise<unknown>[] = [];
  const log: { api: string; status: string; error?: string }[] = [];

  // ── Google Ads Conversion API ─────────────────────────────────
  if (payload.gclid) {
    tasks.push(
      fetch(
        `https://googleads.googleapis.com/v14/customers/${Deno.env.get("GOOGLE_ADS_CUSTOMER_ID")}/conversions:upload`,
        {
          method:  "POST",
          headers: {
            "Authorization": `Bearer ${Deno.env.get("GOOGLE_ADS_TOKEN")}`,
            "Content-Type":  "application/json",
          },
          body: JSON.stringify({
            conversions: [{
              gclid:               payload.gclid,
              conversionName:      payload.event_name,
              conversionDateTime:  new Date().toISOString().replace("Z", "+00:00"),
              conversionValue:     payload.event_value,
              currencyCode:        payload.currency,
              orderId:             payload.conversion_id,
            }],
            partialFailure: true,
          }),
        }
      ).then(async (r) => {
        const body = await r.json();
        log.push({ api: "google_ads", status: r.ok ? "ok" : "error", error: body?.partialFailureError?.message });
      })
    );
  }

  // ── Microsoft Ads Offline Conversions API ─────────────────────
  if (payload.msclkid) {
    tasks.push(
      fetch(
        `https://api.ads.microsoft.com/api/v1/customers/${Deno.env.get("MSFT_ADS_CUSTOMER_ID")}/offline_conversions`,
        {
          method:  "POST",
          headers: {
            "Authorization": `Bearer ${Deno.env.get("MSFT_ADS_TOKEN")}`,
            "Content-Type":  "application/json",
          },
          body: JSON.stringify({
            offlineConversions: [{
              conversionName:         payload.event_name,
              conversionTime:         new Date().toISOString(),
              conversionValue:        String(payload.event_value),
              conversionCurrencyCode: payload.currency,
              msclkid:                payload.msclkid,
              adjustmentType:         "New",
            }],
          }),
        }
      ).then(async (r) => {
        log.push({ api: "microsoft_ads", status: r.ok ? "ok" : "error" });
      })
    );
  }

  // ── Meta Conversions API (CAPI) ───────────────────────────────
  if (payload.fbclid) {
    const pixelId      = Deno.env.get("META_PIXEL_ID");
    const accessToken  = Deno.env.get("META_PAGE_ACCESS_TOKEN");
    const eventTime    = Math.floor(Date.now() / 1000);

    tasks.push(
      fetch(
        `https://graph.facebook.com/v18.0/${pixelId}/events?access_token=${accessToken}`,
        {
          method:  "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            data: [{
              event_name:        payload.event_name === 'form_submission' ? 'Lead' : 'Purchase',
              event_time:        eventTime,
              action_source:     "website",
              event_source_url:  "",
              user_data: {
                fbp:   payload.fbclid,
                em:    payload.email   ? await hashSha256(payload.email)   : undefined,
                ph:    payload.phone   ? await hashSha256(payload.phone)   : undefined,
                client_user_agent: "",
              },
              custom_data: {
                currency: payload.currency,
                value:    payload.event_value,
              },
            }],
            test_event_code: Deno.env.get("META_TEST_EVENT_CODE"), // Remove in prod
          }),
        }
      ).then(async (r) => {
        log.push({ api: "meta_capi", status: r.ok ? "ok" : "error" });
      })
    );
  }

  // ── HighLevel Contact Upsert ──────────────────────────────────
  if (payload.email) {
    tasks.push(
      fetch("https://api.gohighlevel.com/v1/contacts/", {
        method:  "POST",
        headers: {
          "Authorization": `Bearer ${Deno.env.get("GHL_API_KEY")}`,
          "Content-Type":  "application/json",
        },
        body: JSON.stringify({
          locationId: Deno.env.get("GHL_LOCATION_ID"),
          email:      payload.email,
          phone:      payload.phone,
          customFields: {
            visitor_id:       payload.visitor_id,
            gclid:            payload.gclid    ?? "",
            msclkid:          payload.msclkid  ?? "",
            fbclid:           payload.fbclid   ?? "",
            conversion_event: payload.event_name,
            conversion_value: String(payload.event_value),
          },
        }),
      }).then(async (r) => {
        log.push({ api: "highlevel", status: r.ok ? "ok" : "error" });
      })
    );
  }

  await Promise.allSettled(tasks);

  return new Response(JSON.stringify({ success: true, log }), {
    headers: { "Content-Type": "application/json" },
  });
});

// SHA-256 hashing for Meta CAPI PII normalization
async function hashSha256(value: string): Promise<string> {
  const normalized = value.toLowerCase().trim();
  const data       = new TextEncoder().encode(normalized);
  const hashBuffer = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}
```

#### 2. Deploy Edge Function

```bash
supabase functions deploy track-conversion --no-verify-jwt
```

Set secrets in Supabase Dashboard → Settings → Edge Functions:
```bash
supabase secrets set GOOGLE_ADS_CUSTOMER_ID=xxx GOOGLE_ADS_TOKEN=xxx
supabase secrets set MSFT_ADS_CUSTOMER_ID=xxx MSFT_ADS_TOKEN=xxx
supabase secrets set META_PIXEL_ID=xxx META_PAGE_ACCESS_TOKEN=xxx META_TEST_EVENT_CODE=xxx
supabase secrets set GHL_API_KEY=xxx GHL_LOCATION_ID=xxx
```

### Success Criteria

#### Automated Verification:
- [ ] `supabase functions deploy track-conversion` succeeds with no TypeScript errors
- [ ] Test invocation via Supabase Dashboard → Edge Functions → Invoke: send a payload with `gclid = "TEST"` and `email = "test@test.com"` — response returns `{ success: true, log: [...] }`

#### Manual Verification:
- [ ] In Google Ads Conversion Import (UI): confirm test conversion appears with status "Processed" (requires real gclid from a live ad click)
- [ ] In Meta Events Manager → Test Events: confirm "Lead" event fires when `META_TEST_EVENT_CODE` is active
- [ ] HighLevel Contacts: confirm contact is created with correct custom fields

---

## Phase 6: Attribution Engine

### Overview
SQL views wrap the attribution CTEs from the blueprint. `pg_cron` jobs run daily at 6 AM and weekly on Mondays to populate the `attribution_reports` table. An additional view exposes real-time CPA by channel for the dashboard.

### Changes Required

#### 1. Attribution Views

**`supabase/migrations/0012_attribution_views.sql`**
```sql
-- First-touch attribution view
CREATE OR REPLACE VIEW first_touch_attribution AS
WITH first_touch AS (
  SELECT DISTINCT ON (c.conversion_id)
    c.conversion_id, c.tenant_id, c.lead_id, c.revenue,
    t.campaign_id, t.source, t.medium, t.gclid
  FROM conversions c
  JOIN sessions   s ON c.session_id   = s.session_id
  JOIN touchpoints t ON t.session_id  = s.session_id
  WHERE t.clicked_at <= c.occurred_at
    AND t.clicked_at >= c.occurred_at - INTERVAL '90 days'
  ORDER BY c.conversion_id, t.clicked_at ASC
)
SELECT
  ft.tenant_id, ft.source, ft.medium, ft.campaign_id,
  COUNT(*)                                              AS leads,
  SUM(ft.revenue)                                       AS first_touch_revenue,
  SUM(cdc.cost)                                         AS ad_spend,
  ROUND(SUM(ft.revenue) / NULLIF(SUM(cdc.cost), 0), 2) AS roas,
  ROUND(SUM(cdc.cost)   / NULLIF(COUNT(*), 0),      2) AS cpl
FROM first_touch ft
LEFT JOIN campaign_daily_costs cdc
  ON cdc.campaign_id = ft.campaign_id
  AND cdc.date >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY ft.tenant_id, ft.source, ft.medium, ft.campaign_id;

-- Last-touch attribution view
CREATE OR REPLACE VIEW last_touch_attribution AS
WITH last_touch AS (
  SELECT DISTINCT ON (c.conversion_id)
    c.conversion_id, c.tenant_id, c.lead_id, c.revenue,
    t.campaign_id, t.source, t.medium, t.keyword
  FROM conversions c
  JOIN sessions    s ON c.session_id  = s.session_id
  JOIN touchpoints t ON t.session_id  = s.session_id
  WHERE t.clicked_at <= c.occurred_at
    AND t.clicked_at >= c.occurred_at - INTERVAL '90 days'
  ORDER BY c.conversion_id, t.clicked_at DESC
)
SELECT
  lt.tenant_id, lt.source, lt.medium, lt.campaign_id, lt.keyword,
  COUNT(*)                                              AS leads,
  SUM(lt.revenue)                                       AS last_touch_revenue,
  SUM(cdc.cost)                                         AS ad_spend,
  ROUND(SUM(lt.revenue) / NULLIF(SUM(cdc.cost), 0), 2) AS roas,
  ROUND(SUM(cdc.cost)   / NULLIF(COUNT(*), 0),      2) AS cpl
FROM last_touch lt
LEFT JOIN campaign_daily_costs cdc
  ON cdc.campaign_id = lt.campaign_id
  AND cdc.date >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY lt.tenant_id, lt.source, lt.medium, lt.campaign_id, lt.keyword;

-- Real-time CPA by channel (used by dashboard — no join to campaign_daily_costs)
CREATE OR REPLACE VIEW cpa_by_channel AS
SELECT
  c.tenant_id,
  CASE
    WHEN s.gclid   IS NOT NULL THEN 'Google Ads'
    WHEN s.msclkid IS NOT NULL THEN 'Microsoft Ads'
    WHEN s.fbclid  IS NOT NULL THEN 'Facebook'
    WHEN s.utm_source IS NOT NULL THEN s.utm_source
    ELSE 'Direct / Other'
  END AS channel,
  COUNT(DISTINCT c.conversion_id)                                       AS total_leads,
  COUNT(DISTINCT CASE WHEN o.deal_status='won' THEN c.conversion_id END) AS closed_deals,
  SUM(CASE WHEN o.deal_status='won' THEN o.revenue ELSE 0 END)         AS won_revenue
FROM conversions c
JOIN sessions s ON c.session_id = s.session_id
LEFT JOIN crm_opportunities o ON o.conversion_id = c.conversion_id
WHERE c.occurred_at >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY c.tenant_id, 2;
```

#### 2. pg_cron Scheduled Jobs

**`supabase/migrations/0013_cron_jobs.sql`**
```sql
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- Daily first-touch snapshot at 6 AM UTC
SELECT cron.schedule('daily-first-touch', '0 6 * * *', $$
  INSERT INTO attribution_reports
    (report_date, model, tenant_id, source, campaign_id, leads, revenue, ad_spend, roas, cpl)
  SELECT
    CURRENT_DATE - 1, 'first_touch',
    tenant_id, source, campaign_id, leads,
    first_touch_revenue, ad_spend, roas, cpl
  FROM first_touch_attribution
  ON CONFLICT DO NOTHING;
$$);

-- Weekly linear attribution every Monday 7 AM UTC
SELECT cron.schedule('weekly-linear-attr', '0 7 * * 1', $$
  INSERT INTO attribution_reports
    (report_date, model, tenant_id, source, campaign_id, revenue, ad_spend, roas)
  WITH linear AS (
    SELECT
      c.tenant_id,
      t.source, t.campaign_id,
      c.revenue, c.conversion_id,
      COUNT(*) OVER (PARTITION BY c.conversion_id) AS total_touches
    FROM conversions c
    JOIN sessions    s ON c.session_id  = s.session_id
    JOIN touchpoints t ON t.session_id  = s.session_id
    WHERE t.clicked_at <= c.occurred_at
      AND c.occurred_at >= CURRENT_DATE - 7
  )
  SELECT
    CURRENT_DATE - 7, 'linear',
    tenant_id, source, campaign_id,
    SUM(revenue / total_touches) AS linear_revenue,
    SUM(cdc.cost)                AS ad_spend,
    ROUND(SUM(revenue / total_touches) / NULLIF(SUM(cdc.cost), 0), 2) AS roas
  FROM linear
  LEFT JOIN campaign_daily_costs cdc USING (campaign_id)
  WHERE cdc.date >= CURRENT_DATE - 7
  GROUP BY tenant_id, source, campaign_id
  ON CONFLICT DO NOTHING;
$$);
```

### Success Criteria

#### Automated Verification:
- [ ] `SELECT * FROM first_touch_attribution WHERE tenant_id = '<test_tenant>'` returns rows after seeding test data
- [ ] `SELECT * FROM cron.job` returns 2 scheduled jobs
- [ ] Manually trigger the cron job: `SELECT cron.run_job('daily-first-touch')` and confirm a row is inserted into `attribution_reports`

#### Manual Verification:
- [ ] Insert a test `conversion` + `touchpoint` row for a test tenant; verify the views return the expected ROAS and CPL values with a hand-calculated check

---

## Phase 7: Dashboard UI

### Overview
App Router dashboard with a shadcn/ui sidebar layout. Three pages: Attribution Reports (first-touch / last-touch / CPA table), Leads (enriched lead list with ad attribution data), and Settings (tenant switcher). All data fetched server-side via Supabase Server Client for zero client-side waterfall.

### Changes Required

#### 1. shadcn/ui Components to Install

```bash
pnpm dlx shadcn@latest add sidebar card table tabs badge select
```

#### 2. Dashboard Layout

**`src/app/(dashboard)/layout.tsx`**
```typescript
import { Sidebar } from '@/components/dashboard/Sidebar';
import { createClient } from '@/lib/supabase/server';
import { redirect } from 'next/navigation';

export default async function DashboardLayout({ children }: { children: React.ReactNode }) {
  const supabase = createClient();
  const { data: { user } } = await supabase.auth.getUser();
  if (!user) redirect('/login');

  return (
    <div className="flex h-screen">
      <Sidebar />
      <main className="flex-1 overflow-auto p-6 bg-slate-50">
        {children}
      </main>
    </div>
  );
}
```

**`src/components/dashboard/Sidebar.tsx`**
```typescript
import Link from 'next/link';
import { BarChart3, Users, Settings } from 'lucide-react';

const nav = [
  { href: '/attribution', label: 'Attribution', icon: BarChart3 },
  { href: '/leads',       label: 'Leads',       icon: Users },
  { href: '/settings',    label: 'Settings',    icon: Settings },
];

export function Sidebar() {
  return (
    <aside className="w-60 bg-white border-r border-slate-200 flex flex-col p-4 gap-2">
      <div className="text-lg font-semibold text-slate-900 mb-4">CDP ·</div>
      {nav.map(({ href, label, icon: Icon }) => (
        <Link
          key={href}
          href={href}
          className="flex items-center gap-3 px-3 py-2 rounded-md text-sm text-slate-600 hover:bg-slate-100 hover:text-slate-900 transition-colors"
        >
          <Icon className="w-4 h-4" />
          {label}
        </Link>
      ))}
    </aside>
  );
}
```

#### 3. Attribution Page

**`src/app/(dashboard)/attribution/page.tsx`**
```typescript
import { createServiceClient } from '@/lib/supabase/server';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs';
import { AttributionTable } from '@/components/dashboard/AttributionTable';

// Replace with real tenant resolution from session in production
const DEMO_TENANT_ID = process.env.DEMO_TENANT_ID!;

export default async function AttributionPage() {
  const supabase = createServiceClient();

  const [{ data: firstTouch }, { data: lastTouch }, { data: byChannel }] = await Promise.all([
    supabase.from('first_touch_attribution').select('*').eq('tenant_id', DEMO_TENANT_ID),
    supabase.from('last_touch_attribution').select('*').eq('tenant_id', DEMO_TENANT_ID),
    supabase.from('cpa_by_channel').select('*').eq('tenant_id', DEMO_TENANT_ID),
  ]);

  return (
    <div className="space-y-6">
      <h1 className="text-2xl font-bold text-slate-900">Attribution Reports</h1>

      {/* KPI Cards */}
      <div className="grid grid-cols-3 gap-4">
        <Card>
          <CardHeader className="pb-2"><CardTitle className="text-sm text-slate-500">Total Leads (90d)</CardTitle></CardHeader>
          <CardContent><p className="text-3xl font-bold">{byChannel?.reduce((a, r) => a + (r.total_leads ?? 0), 0) ?? 0}</p></CardContent>
        </Card>
        <Card>
          <CardHeader className="pb-2"><CardTitle className="text-sm text-slate-500">Closed Deals</CardTitle></CardHeader>
          <CardContent><p className="text-3xl font-bold">{byChannel?.reduce((a, r) => a + (r.closed_deals ?? 0), 0) ?? 0}</p></CardContent>
        </Card>
        <Card>
          <CardHeader className="pb-2"><CardTitle className="text-sm text-slate-500">Won Revenue</CardTitle></CardHeader>
          <CardContent>
            <p className="text-3xl font-bold">
              R$ {byChannel?.reduce((a, r) => a + Number(r.won_revenue ?? 0), 0).toFixed(2)}
            </p>
          </CardContent>
        </Card>
      </div>

      {/* Attribution Tables */}
      <Tabs defaultValue="first_touch">
        <TabsList>
          <TabsTrigger value="first_touch">First Touch</TabsTrigger>
          <TabsTrigger value="last_touch">Last Touch</TabsTrigger>
          <TabsTrigger value="channel">By Channel</TabsTrigger>
        </TabsList>
        <TabsContent value="first_touch">
          <AttributionTable data={firstTouch ?? []} model="first_touch" />
        </TabsContent>
        <TabsContent value="last_touch">
          <AttributionTable data={lastTouch ?? []} model="last_touch" />
        </TabsContent>
        <TabsContent value="channel">
          <AttributionTable data={byChannel ?? []} model="channel" />
        </TabsContent>
      </Tabs>
    </div>
  );
}
```

**`src/components/dashboard/AttributionTable.tsx`**
```typescript
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { Badge } from '@/components/ui/badge';

interface Props {
  data:  Record<string, unknown>[];
  model: 'first_touch' | 'last_touch' | 'channel';
}

const SOURCE_COLOR: Record<string, string> = {
  google:    'bg-blue-100 text-blue-800',
  bing:      'bg-green-100 text-green-800',
  facebook:  'bg-indigo-100 text-indigo-800',
};

export function AttributionTable({ data, model }: Props) {
  if (!data.length) return <p className="text-sm text-slate-500 py-4">No data yet.</p>;

  return (
    <Table>
      <TableHeader>
        <TableRow>
          {model === 'channel' ? (
            <>
              <TableHead>Channel</TableHead>
              <TableHead className="text-right">Leads</TableHead>
              <TableHead className="text-right">Closed</TableHead>
              <TableHead className="text-right">Revenue</TableHead>
            </>
          ) : (
            <>
              <TableHead>Source</TableHead>
              <TableHead>Campaign</TableHead>
              <TableHead className="text-right">Leads</TableHead>
              <TableHead className="text-right">Revenue</TableHead>
              <TableHead className="text-right">Ad Spend</TableHead>
              <TableHead className="text-right">ROAS</TableHead>
              <TableHead className="text-right">CPL</TableHead>
            </>
          )}
        </TableRow>
      </TableHeader>
      <TableBody>
        {data.map((row, i) => (
          <TableRow key={i}>
            {model === 'channel' ? (
              <>
                <TableCell>{String(row.channel)}</TableCell>
                <TableCell className="text-right">{String(row.total_leads)}</TableCell>
                <TableCell className="text-right">{String(row.closed_deals)}</TableCell>
                <TableCell className="text-right">R$ {Number(row.won_revenue).toFixed(2)}</TableCell>
              </>
            ) : (
              <>
                <TableCell>
                  <Badge className={SOURCE_COLOR[String(row.source)] ?? ''}>
                    {String(row.source)}
                  </Badge>
                </TableCell>
                <TableCell className="font-mono text-xs">{String(row.campaign_id ?? '—')}</TableCell>
                <TableCell className="text-right">{String(row.leads)}</TableCell>
                <TableCell className="text-right">R$ {Number(row[model === 'first_touch' ? 'first_touch_revenue' : 'last_touch_revenue'] ?? 0).toFixed(2)}</TableCell>
                <TableCell className="text-right">R$ {Number(row.ad_spend ?? 0).toFixed(2)}</TableCell>
                <TableCell className="text-right font-semibold">{String(row.roas ?? '—')}x</TableCell>
                <TableCell className="text-right">R$ {Number(row.cpl ?? 0).toFixed(2)}</TableCell>
              </>
            )}
          </TableRow>
        ))}
      </TableBody>
    </Table>
  );
}
```

#### 4. Leads Page

**`src/app/(dashboard)/leads/page.tsx`**
```typescript
import { createServiceClient } from '@/lib/supabase/server';
import { LeadsTable } from '@/components/dashboard/LeadsTable';

const DEMO_TENANT_ID = process.env.DEMO_TENANT_ID!;

export default async function LeadsPage() {
  const supabase = createServiceClient();

  const { data: leads } = await supabase
    .from('leads')
    .select(`
      lead_id, email, phone, first_name, last_name, lead_status, lead_score, created_at,
      conversions(conversion_type, occurred_at, form_fields),
      identity_map(visitor_id)
    `)
    .eq('tenant_id', DEMO_TENANT_ID)
    .order('created_at', { ascending: false })
    .limit(100);

  return (
    <div className="space-y-6">
      <h1 className="text-2xl font-bold text-slate-900">Leads</h1>
      <LeadsTable leads={leads ?? []} />
    </div>
  );
}
```

### Success Criteria

#### Automated Verification:
- [ ] `pnpm build` passes with 0 TypeScript errors — all data shapes from Supabase views must match component props
- [ ] `pnpm lint` passes

#### Manual Verification:
- [ ] Dashboard `/attribution` page loads and renders KPI cards and all 3 attribution tabs
- [ ] With test data seeded, First Touch table shows correct ROAS values (cross-check against raw SQL query)
- [ ] Leads page shows enriched lead rows with conversion data
- [ ] Lighthouse run on `/attribution` page: Performance ≥ 95, Accessibility = 100 (shadcn/ui is ARIA-compliant)
- [ ] Tenant isolation: logged in as Clinic A user, confirm Clinic B data is not visible in any table

---

## End-to-End Verification Checklist

Run this after all 7 phases are complete:

1. **Ad Click Simulation**: Open `localhost:3000?gclid=E2E_TEST_001&utm_source=google&utm_medium=cpc&utm_campaign=chiropractor-near-me`
2. **Visitor Check**: Confirm `__cdp_vid` cookie set, `cdp_first_touch` in localStorage
3. **DB Check**: `SELECT * FROM sessions WHERE gclid = 'E2E_TEST_001'` returns 1 row
4. **Form Submit**: Fill and submit contact form → check `leads` table has new row, `conversions` has new row, `identity_map` links visitor → lead
5. **Fan-Out Check**: `track-conversion` edge function log shows all 4 APIs attempted
6. **Attribution Check**: Run `SELECT * FROM first_touch_attribution` — new lead appears attributed to `google / cpc / chiropractor-near-me`
7. **Dashboard Check**: Refresh `/attribution` — new lead appears in First Touch table
8. **Lighthouse**: Run on landing page → target 100/100

---

## Environment Variables Summary

```bash
# Supabase
NEXT_PUBLIC_SUPABASE_URL=
NEXT_PUBLIC_SUPABASE_ANON_KEY=
SUPABASE_SERVICE_ROLE_KEY=

# Google Ads
GOOGLE_ADS_CUSTOMER_ID=
GOOGLE_ADS_TOKEN=

# Microsoft Ads
MSFT_ADS_CUSTOMER_ID=
MSFT_ADS_TOKEN=

# Meta CAPI
META_PIXEL_ID=
META_PAGE_ACCESS_TOKEN=
META_TEST_EVENT_CODE=        # Remove before production

# HighLevel
GHL_API_KEY=
GHL_LOCATION_ID=
GHL_WEBHOOK_SECRET=

# Dashboard
DEMO_TENANT_ID=              # Replace with real tenant resolution logic
```

---

## Dependencies Summary

```json
{
  "dependencies": {
    "next":                        "^15.0.0",
    "@supabase/supabase-js":       "^2.x",
    "@supabase/ssr":               "^0.x",
    "@fingerprintjs/fingerprintjs": "^4.x",
    "ua-parser-js":                "^1.x",
    "lucide-react":                "^0.x",
    "tailwindcss":                 "^3.x"
  }
}
```

---

## References

- Blueprint: `CDP_Blueprint.md`
- Supabase SSR docs: https://supabase.com/docs/guides/auth/server-side/nextjs
- Google Ads Conversion Upload API: v14
- Meta CAPI: Graph API v18.0
- FingerprintJS OSS → Pro migration path: replace import + add apiKey only
