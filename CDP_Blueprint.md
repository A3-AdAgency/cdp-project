# CDP Blueprint: Ad Click → CRM Conversion Tracking System

**Date**: 2026-03-21
**Research Areas**: Persistent Identification · Ad-Tech Parameters · Data Infrastructure · Server-Side Tracking · ROI Attribution

---

## Overview

This document is the complete technical blueprint for building a Customer Data Platform (CDP) that tracks a user's full journey from the first ad click (Google/Bing) to the final conversion in HighLevel CRM. The system is organized into five pillars:

1. **Persistent Identification** — Anonymous visitor fingerprinting across sessions
2. **Ad-Tech Parameter Capture** — GCLID, MSCLKID, UTMs via JavaScript
3. **Data Infrastructure** — PostgreSQL/Supabase schema design
4. **Server-Side Tracking** — Conversion APIs + HighLevel integration
5. **ROI Calculation** — First Touch / Last Touch attribution reports

---

## Pillar 1: Persistent Identification

### How a Visitor Gets a Stable ID

The goal is to assign a unique `visitor_id` to every anonymous user that survives across multiple sessions, page navigations, and browser restarts.

#### Recommended: Hybrid (Server-Set Cookie + localStorage)

```
1. User makes first request (no visitor_id yet)
2. Server generates visitor_id: UUID v4
3. Server stores in DB: INSERT INTO visitors (visitor_id, created_at, ip, user_agent)
4. Server sets HttpOnly cookie:
   Set-Cookie: __cdp_vid=550e8400-...; Path=/; Domain=.yourdomain.com;
               HttpOnly; Secure; SameSite=Lax; Max-Age=31536000
5. Client also stores in localStorage for quick JS access:
   localStorage.setItem("cdp_visitor_id", "550e8400-...")
6. On every subsequent request, server reads HttpOnly cookie as authoritative source
```

**Cookie attribute breakdown:**
| Attribute | Value | Purpose |
|-----------|-------|---------|
| `HttpOnly` | — | Blocks JS access; prevents XSS theft |
| `Secure` | — | HTTPS only |
| `SameSite=Lax` | — | Sent on top-level navigation; blocks CSRF |
| `Domain=.yourdomain.com` | — | Shared across subdomains |
| `Max-Age=31536000` | 1 year | Long-lived persistence |

#### Client-Side ID Generation (Fallback)

```javascript
function getOrCreateVisitorId() {
  let vid = localStorage.getItem('cdp_visitor_id');
  if (!vid) {
    vid = crypto.randomUUID(); // Native browser API
    localStorage.setItem('cdp_visitor_id', vid);
  }
  return vid;
}
```

### Browser Fingerprinting (Session Recovery)

When cookies/localStorage are cleared, a device fingerprint is used to re-link the user to their prior `visitor_id`. The fingerprint is a hash of stable browser signals:

**Signals combined by FingerprintJS:**
- Canvas rendering hash (GPU-specific pixel output)
- WebGL vendor/renderer string
- Screen: `width`, `height`, `colorDepth`, `pixelDepth`
- Timezone: `Intl.DateTimeFormat().resolvedOptions().timeZone`
- Hardware: `navigator.hardwareConcurrency`, `navigator.deviceMemory`
- Platform: `navigator.userAgent`, `navigator.language`

**Recovery flow:**
```sql
-- On page load with missing cookie, try to restore by fingerprint
SELECT visitor_id FROM devices
WHERE fingerprint = $1
  AND last_seen_at > NOW() - INTERVAL '30 days'
LIMIT 1;
-- If found with high confidence → restore visitor_id, set new cookie
```

### ITP/ETP Handling (Safari/Firefox)

| Browser | Restriction | Mitigation |
|---------|-------------|------------|
| Safari ITP 12.1+ | Caps 1st-party tracking cookies to 7 days | Re-set cookie server-side on each visit |
| Firefox ETP | Blocks 3rd-party cookies; partitions localStorage | Use 1st-party only; server-side sessions |
| Chrome (2025+) | Phase-out of 3rd-party cookies | Already using 1st-party; no change needed |

### Identity Stitching (Anonymous → Known)

When a user fills a form or logs in, the anonymous `visitor_id` is linked to the `lead_id`:

```sql
-- On form submission, link visitor to lead
INSERT INTO identity_map (visitor_id, lead_id, identification_method, confidence_score)
VALUES ($visitor_id, $lead_id, 'form_submission', 1.0)
ON CONFLICT (tenant_id, visitor_id, lead_id) DO NOTHING;

-- Backfill all prior anonymous events with the discovered lead_id
UPDATE events SET lead_id = $lead_id
WHERE visitor_id = $visitor_id AND lead_id IS NULL;
```

---

## Pillar 2: Capturing Ad-Tech Parameters

### What to Capture

| Parameter | Source | What It Is |
|-----------|--------|------------|
| `gclid` | Google Ads auto-tag | 32-char click ID appended to destination URL |
| `msclkid` | Microsoft Ads auto-tag | Bing click ID appended to destination URL |
| `utm_source` | Manual/auto | Traffic source (google, facebook, newsletter) |
| `utm_medium` | Manual/auto | Channel (cpc, organic, email) |
| `utm_campaign` | Manual/auto | Campaign name |
| `utm_term` | Manual | Paid keyword |
| `utm_content` | Manual | Ad variant |

### JavaScript Capture Snippet (place in `<head>`)

```javascript
(function() {
  'use strict';

  // 1. Extract from current URL
  const params = new URLSearchParams(window.location.search);
  const captured = {
    gclid:        params.get('gclid'),
    msclkid:      params.get('msclkid'),
    fbclid:       params.get('fbclid'),
    utm_source:   params.get('utm_source'),
    utm_medium:   params.get('utm_medium'),
    utm_campaign: params.get('utm_campaign'),
    utm_term:     params.get('utm_term'),
    utm_content:  params.get('utm_content'),
    capturedAt:   new Date().toISOString(),
    pageUrl:      window.location.href
  };

  // Filter nulls
  const hasValue = Object.values(captured).some(v => v && v !== captured.capturedAt && v !== captured.pageUrl);
  if (!hasValue) return;

  // 2. First-touch: only set if not already stored
  if (!localStorage.getItem('cdp_first_touch')) {
    localStorage.setItem('cdp_first_touch', JSON.stringify(captured));
    // Mirror as cookie for server-side access
    document.cookie = `__cdp_ft=${encodeURIComponent(JSON.stringify(captured))}; Path=/; Max-Age=7776000; Secure; SameSite=Lax`;
  }

  // 3. Last-touch: always overwrite
  localStorage.setItem('cdp_last_touch', JSON.stringify(captured));
  document.cookie = `__cdp_lt=${encodeURIComponent(JSON.stringify(captured))}; Path=/; Max-Age=7776000; Secure; SameSite=Lax`;
})();
```

### 90-Day Attribution Window (GCLID/MSCLKID)

Both Google and Microsoft use a 90-day attribution window. Implement expiry:

```javascript
class ClickIDTracker {
  store(clickId, source) { // source: 'gclid' | 'msclkid'
    const expiry = new Date();
    expiry.setDate(expiry.getDate() + 90);
    const data = { value: clickId, source, expiresAt: expiry.toISOString() };
    localStorage.setItem(`cdp_${source}`, JSON.stringify(data));
    document.cookie = `${source}=${clickId}; Path=/; Max-Age=${90*86400}; Secure; SameSite=Lax`;
  }

  get(source) {
    const raw = localStorage.getItem(`cdp_${source}`);
    if (!raw) return null;
    const data = JSON.parse(raw);
    if (new Date() > new Date(data.expiresAt)) {
      localStorage.removeItem(`cdp_${source}`);
      return null;
    }
    return data.value;
  }
}
```

### Attaching to Form Submissions (Hidden Fields)

```javascript
document.addEventListener('DOMContentLoaded', () => {
  const firstTouch = JSON.parse(localStorage.getItem('cdp_first_touch') || '{}');
  const lastTouch  = JSON.parse(localStorage.getItem('cdp_last_touch')  || '{}');
  const visitorId  = localStorage.getItem('cdp_visitor_id');

  document.querySelectorAll('form').forEach(form => {
    form.addEventListener('submit', () => {
      const inject = { ...firstTouch, ...lastTouch, visitor_id: visitorId };
      Object.entries(inject).forEach(([k, v]) => {
        if (!v || form.querySelector(`[name="${k}"]`)) return;
        const input = document.createElement('input');
        input.type = 'hidden';
        input.name = k;
        input.value = v;
        form.appendChild(input);
      });
    });
  });
});
```

### GTM Integration

In Google Tag Manager, create a **Custom JavaScript Variable** for each param:

```javascript
// GTM Variable: "CDP - GCLID"
function() {
  var params = new URLSearchParams(window.location.search);
  return params.get('gclid') || '';
}
```

Then push to dataLayer on every page load via a Custom HTML tag:

```javascript
window.dataLayer = window.dataLayer || [];
window.dataLayer.push({
  event: 'cdp_params_captured',
  gclid:      '{{CDP - GCLID}}',
  utm_source: '{{CDP - UTM Source}}',
  // ...
});
```

---

## Pillar 3: Data Infrastructure (PostgreSQL / Supabase)

### Core Table Map

```
organizations (tenants)
    │
    ├── visitors          ← anonymous profiles
    │       │
    │       ├── sessions  ← individual visits (UTMs, click IDs stored here)
    │       │       │
    │       │       └── events        ← all interactions (immutable log)
    │       │       └── touchpoints   ← ad clicks with cost data
    │       │
    │       └── devices   ← fingerprint per device
    │
    ├── leads             ← identified contacts (CRM entities)
    │
    ├── identity_map      ← visitor_id ↔ lead_id stitching
    │
    └── conversions       ← form fills, purchases, deals (with revenue)
```

### DDL: Core Tables

```sql
-- VISITORS (anonymous profiles)
CREATE TABLE visitors (
  visitor_id        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES organizations(id),
  first_seen_at     TIMESTAMPTZ DEFAULT NOW(),
  last_seen_at      TIMESTAMPTZ DEFAULT NOW(),
  device_fingerprint TEXT,
  ip_address        INET,
  user_agent        TEXT,
  location_country  VARCHAR(2),
  created_at        TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON visitors(tenant_id);
CREATE INDEX ON visitors(device_fingerprint);

-- SESSIONS (one row per browsing session)
CREATE TABLE sessions (
  session_id    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  visitor_id    UUID NOT NULL REFERENCES visitors(visitor_id),
  tenant_id     UUID NOT NULL REFERENCES organizations(id),
  started_at    TIMESTAMPTZ DEFAULT NOW(),
  ended_at      TIMESTAMPTZ,
  entry_url     TEXT,
  referrer_url  TEXT,
  -- Ad-tech parameters
  gclid         VARCHAR(255),
  msclkid       VARCHAR(255),
  fbclid        VARCHAR(255),
  utm_source    VARCHAR(255),
  utm_medium    VARCHAR(255),
  utm_campaign  VARCHAR(255),
  utm_term      VARCHAR(255),
  utm_content   VARCHAR(255),
  -- First / Last touch snapshots
  first_touch_data JSONB,
  last_touch_data  JSONB,
  -- Device
  device_type   VARCHAR(50),  -- 'mobile' | 'tablet' | 'desktop'
  browser_name  VARCHAR(100),
  os_name       VARCHAR(100),
  is_active     BOOLEAN DEFAULT TRUE,
  page_views    INT DEFAULT 0,
  updated_at    TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON sessions(visitor_id, started_at DESC);
CREATE INDEX ON sessions(tenant_id, started_at DESC);
CREATE INDEX ON sessions(gclid) WHERE gclid IS NOT NULL;
CREATE INDEX ON sessions(msclkid) WHERE msclkid IS NOT NULL;

-- EVENTS (immutable event log — event sourcing)
CREATE TABLE events (
  event_id         UUID NOT NULL,
  occurred_at      TIMESTAMPTZ NOT NULL,
  tenant_id        UUID NOT NULL,
  visitor_id       UUID REFERENCES visitors(visitor_id),
  session_id       UUID NOT NULL REFERENCES sessions(session_id),
  lead_id          UUID REFERENCES leads(lead_id),
  event_type       VARCHAR(100) NOT NULL,  -- 'pageview' | 'click' | 'form_submission'
  event_category   VARCHAR(100),           -- 'engagement' | 'conversion'
  event_name       VARCHAR(255) NOT NULL,
  page_url         TEXT,
  event_properties JSONB,
  ip_address       INET,
  PRIMARY KEY (event_id, occurred_at)
) PARTITION BY RANGE (DATE_TRUNC('month', occurred_at));

-- Monthly partitions (use pg_partman in production)
CREATE TABLE events_2026_03 PARTITION OF events
  FOR VALUES FROM ('2026-03-01') TO ('2026-04-01');
CREATE TABLE events_2026_04 PARTITION OF events
  FOR VALUES FROM ('2026-04-01') TO ('2026-05-01');

-- BRIN index for time-series (90% smaller than B-tree)
CREATE INDEX ON events USING BRIN (occurred_at) WITH (pages_per_range = 128);
CREATE INDEX ON events(visitor_id, occurred_at DESC);
CREATE INDEX ON events(session_id, occurred_at DESC);
CREATE INDEX ON events(tenant_id, visitor_id, occurred_at DESC);
-- Partial index: only conversion events
CREATE INDEX ON events(tenant_id, visitor_id, occurred_at DESC)
  WHERE event_category = 'conversion';
-- GIN index for JSONB properties
CREATE INDEX ON events USING GIN (event_properties);

-- LEADS (identified contacts / CRM records)
CREATE TABLE leads (
  lead_id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES organizations(id),
  email            VARCHAR(255),
  phone            VARCHAR(20),
  first_name       VARCHAR(100),
  last_name        VARCHAR(100),
  company_name     VARCHAR(255),
  lead_status      VARCHAR(50),  -- 'prospect' | 'qualified' | 'customer' | 'lost'
  lead_score       INT DEFAULT 0,
  -- CRM sync
  external_id      VARCHAR(255),  -- HighLevel contact ID
  external_system  VARCHAR(100),  -- 'highlevel'
  synced_at        TIMESTAMPTZ,
  attributes       JSONB,
  created_at       TIMESTAMPTZ DEFAULT NOW(),
  updated_at       TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(tenant_id, email),
  UNIQUE(tenant_id, external_id)
);
CREATE INDEX ON leads(tenant_id, email);
CREATE INDEX ON leads(external_id);

-- IDENTITY MAP (visitor_id ↔ lead_id)
CREATE TABLE identity_map (
  id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id              UUID NOT NULL,
  visitor_id             UUID NOT NULL REFERENCES visitors(visitor_id),
  lead_id                UUID NOT NULL REFERENCES leads(lead_id),
  identified_at          TIMESTAMPTZ DEFAULT NOW(),
  identification_method  VARCHAR(100),  -- 'form_submission' | 'login' | 'api'
  confidence_score       NUMERIC(3,2) DEFAULT 1.0,
  is_primary             BOOLEAN DEFAULT TRUE,
  UNIQUE(tenant_id, visitor_id, lead_id)
);
CREATE INDEX ON identity_map(visitor_id, is_primary);
CREATE INDEX ON identity_map(lead_id);

-- TOUCHPOINTS (ad click records with cost — for attribution)
CREATE TABLE touchpoints (
  touchpoint_id  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL,
  session_id     UUID NOT NULL REFERENCES sessions(session_id),
  visitor_id     UUID REFERENCES visitors(visitor_id),
  lead_id        UUID REFERENCES leads(lead_id),
  channel        VARCHAR(100),   -- 'paid_search' | 'paid_social' | 'organic'
  source         VARCHAR(100),   -- 'google' | 'bing' | 'facebook'
  medium         VARCHAR(100),   -- 'cpc' | 'cpm' | 'organic'
  campaign       VARCHAR(255),
  gclid          VARCHAR(255),
  msclkid        VARCHAR(255),
  ad_group_id    VARCHAR(255),
  keyword        VARCHAR(255),
  match_type     VARCHAR(50),
  cost           NUMERIC(12,2),
  currency       VARCHAR(3) DEFAULT 'BRL',
  clicked_at     TIMESTAMPTZ NOT NULL,
  created_at     TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON touchpoints(visitor_id, clicked_at DESC);
CREATE INDEX ON touchpoints(lead_id, clicked_at DESC);
CREATE INDEX ON touchpoints(gclid) WHERE gclid IS NOT NULL;
CREATE INDEX ON touchpoints(msclkid) WHERE msclkid IS NOT NULL;

-- CONVERSIONS (form fills, deals, purchases)
CREATE TABLE conversions (
  conversion_id       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL,
  visitor_id          UUID REFERENCES visitors(visitor_id),
  lead_id             UUID NOT NULL REFERENCES leads(lead_id),
  session_id          UUID REFERENCES sessions(session_id),
  conversion_type     VARCHAR(100) NOT NULL,  -- 'form_submission' | 'deal_closed'
  revenue             NUMERIC(12,2),
  currency            VARCHAR(3) DEFAULT 'BRL',
  first_touch_channel VARCHAR(100),
  last_touch_channel  VARCHAR(100),
  touch_count         INT,
  form_fields         JSONB,
  occurred_at         TIMESTAMPTZ NOT NULL,
  created_at          TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON conversions(lead_id, occurred_at DESC);
CREATE INDEX ON conversions(tenant_id, occurred_at DESC);

-- CRM OPPORTUNITIES (pipeline stages from HighLevel)
CREATE TABLE crm_opportunities (
  opportunity_id    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL,
  lead_id           UUID NOT NULL REFERENCES leads(lead_id),
  conversion_id     UUID REFERENCES conversions(conversion_id),
  hl_opportunity_id VARCHAR(255),   -- HighLevel internal ID
  pipeline_id       VARCHAR(255),
  stage_id          VARCHAR(255),
  deal_stage        VARCHAR(100),   -- 'Lead' | 'Qualified' | 'Proposal' | 'Closed Won'
  deal_status       VARCHAR(50),    -- 'open' | 'won' | 'lost'
  revenue           NUMERIC(12,2),
  currency          VARCHAR(3) DEFAULT 'BRL',
  closed_at         TIMESTAMPTZ,
  created_at        TIMESTAMPTZ DEFAULT NOW(),
  updated_at        TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX ON crm_opportunities(lead_id, deal_status);

-- CAMPAIGN DAILY COSTS (imported from Google Ads / Bing Ads API)
CREATE TABLE campaign_daily_costs (
  id             BIGSERIAL PRIMARY KEY,
  tenant_id      UUID NOT NULL,
  date           DATE NOT NULL,
  campaign_id    VARCHAR(255) NOT NULL,
  campaign_name  VARCHAR(255),
  ad_group_id    VARCHAR(255),
  keyword        VARCHAR(255),
  match_type     VARCHAR(50),
  impressions    INT DEFAULT 0,
  clicks         INT DEFAULT 0,
  cost           NUMERIC(12,2) NOT NULL,
  currency       VARCHAR(3) DEFAULT 'BRL',
  source         VARCHAR(50),  -- 'google_ads' | 'microsoft_ads'
  UNIQUE(tenant_id, date, campaign_id, ad_group_id, keyword)
);
CREATE INDEX ON campaign_daily_costs(tenant_id, date DESC);
CREATE INDEX ON campaign_daily_costs(campaign_id, date DESC);
```

### Row-Level Security (Supabase Multi-Tenant)

```sql
-- Enable RLS on all tables
ALTER TABLE visitors ENABLE ROW LEVEL SECURITY;
ALTER TABLE sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE events   ENABLE ROW LEVEL SECURITY;
ALTER TABLE leads    ENABLE ROW LEVEL SECURITY;

-- Helper: check if current user belongs to tenant
CREATE OR REPLACE FUNCTION has_tenant_access(p_tenant_id UUID)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM organization_members
    WHERE organization_id = p_tenant_id AND user_id = auth.uid()
  );
END;
$$;

-- Example policy (repeat pattern for all tables)
CREATE POLICY "visitors_tenant_isolation" ON visitors
  FOR ALL USING (has_tenant_access(tenant_id));

-- Events are immutable — no UPDATE/DELETE for regular users
CREATE POLICY "events_no_update" ON events
  FOR UPDATE USING (FALSE);
```

---

## Pillar 4: Server-Side Tracking

### Why Server-Side

| Aspect | Client-Side Pixel | Server-Side API |
|--------|-------------------|-----------------|
| Ad blockers | Blocked | Not blocked (S2S) |
| ITP/Safari | Limited | Bypassed |
| Data accuracy | ~60–80% | ~95–100% |
| PII exposure | Exposed to ad platform JS | You control what's sent |

### Architecture Overview

```
[Browser] ──POST /api/track──▶ [Your Server / Edge Function]
                                        │
                      ┌─────────────────┼───────────────────┐
                      ▼                 ▼                   ▼
              [Google Ads          [Microsoft Ads       [HighLevel
               Conversion API]      Offline Conv API]    Contact API]
```

The client calls YOUR domain endpoint (first-party) — ad blockers cannot block it.

### Supabase Edge Function: Conversion Router

```typescript
// supabase/functions/track-conversion/index.ts
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

interface ConversionPayload {
  event_name: string;
  event_value: number;
  currency: string;
  order_id?: string;
  visitor_id: string;
  gclid?: string;
  msclkid?: string;
  fbclid?: string;
  email?: string;
  phone?: string;
}

serve(async (req: Request) => {
  const payload: ConversionPayload = await req.json();
  const tasks: Promise<unknown>[] = [];

  // ── Google Ads Conversion API ──────────────────────────
  if (payload.gclid) {
    tasks.push(
      fetch(`https://googleads.googleapis.com/v14/customers/${Deno.env.get("GOOGLE_ADS_CUSTOMER_ID")}/conversions:upload`, {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${Deno.env.get("GOOGLE_ADS_TOKEN")}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          conversions: [{
            gclid: payload.gclid,
            conversionName: payload.event_name,
            conversionDateTime: new Date().toISOString().replace("Z", "+00:00"),
            conversionValue: payload.event_value,
            currencyCode: payload.currency,
            orderId: payload.order_id,
          }],
          partialFailure: true,
        }),
      })
    );
  }

  // ── Microsoft Ads Offline Conversions API ──────────────
  if (payload.msclkid) {
    tasks.push(
      fetch(`https://api.ads.microsoft.com/api/v1/customers/${Deno.env.get("MSFT_ADS_CUSTOMER_ID")}/offline_conversions`, {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${Deno.env.get("MSFT_ADS_TOKEN")}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          offlineConversions: [{
            conversionName: payload.event_name,
            conversionTime: new Date().toISOString(),
            conversionValue: payload.event_value.toString(),
            conversionCurrencyCode: payload.currency,
            msclkid: payload.msclkid,
            adjustmentType: "New",
          }],
        }),
      })
    );
  }

  // ── HighLevel Contact Upsert ───────────────────────────
  if (payload.email) {
    const ghlBody = {
      locationId: Deno.env.get("GHL_LOCATION_ID"),
      email: payload.email,
      phone: payload.phone,
      customFields: {
        visitor_id: payload.visitor_id,
        gclid:      payload.gclid    ?? "",
        msclkid:    payload.msclkid  ?? "",
        fbclid:     payload.fbclid   ?? "",
        conversion_event: payload.event_name,
        conversion_value: String(payload.event_value),
      },
    };

    tasks.push(
      fetch("https://api.gohighlevel.com/v1/contacts/", {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${Deno.env.get("GHL_API_KEY")}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(ghlBody),
      })
    );
  }

  const results = await Promise.allSettled(tasks);

  return new Response(JSON.stringify({
    success: true,
    sent_to: results.map((r, i) =>
      r.status === "fulfilled" ? { api: i, ok: true } : { api: i, error: r.reason }
    ),
  }), { headers: { "Content-Type": "application/json" } });
});
```

### Client-Side Call (Appears as First-Party)

```typescript
async function trackConversion(event: ConversionPayload) {
  // Enrich with stored click IDs from localStorage
  const gclid   = JSON.parse(localStorage.getItem('cdp_gclid')   || '{}')?.value;
  const msclkid = JSON.parse(localStorage.getItem('cdp_msclkid') || '{}')?.value;
  const ft      = JSON.parse(localStorage.getItem('cdp_first_touch') || '{}');

  return fetch('/api/track-conversion', {  // YOUR domain — not blocked
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...event, gclid, msclkid, ...ft }),
  });
}
```

### HighLevel Webhook Handler (Receiving New Leads)

```typescript
// POST /webhooks/ghl
import crypto from 'crypto';

function verifySignature(body: string, sig: string, secret: string): boolean {
  const hash = crypto.createHmac('sha256', secret).update(body).digest('hex');
  return hash === sig;
}

export async function ghlWebhookHandler(req: Request) {
  const rawBody = await req.text();
  const sig = req.headers.get('x-ghl-signature') ?? '';

  if (!verifySignature(rawBody, sig, process.env.GHL_WEBHOOK_SECRET!)) {
    return new Response('Unauthorized', { status: 401 });
  }

  const payload = JSON.parse(rawBody);
  const { contact, type } = payload;

  if (type === 'contact.new') {
    // 1. Upsert lead in our DB
    await db.leads.upsert({
      where:  { email: contact.email },
      create: { email: contact.email, phone: contact.phone, external_id: contact.id, external_system: 'highlevel' },
      update: { synced_at: new Date() },
    });

    // 2. Trigger server-side conversion to Google/Bing
    const gclid = contact.customFields?.gclid;
    if (gclid) {
      await sendGoogleAdsConversion({ gclid, conversionName: 'lead_form', conversionValue: 0 });
    }
  }

  return new Response('OK');
}
```

### Queue-Based Reliability (BullMQ)

```typescript
import Queue from 'bull';

const conversionQueue = new Queue('conversions', { redis: { host: process.env.REDIS_HOST } });

// Enqueue (non-blocking)
await conversionQueue.add(payload, {
  attempts: 5,
  backoff: { type: 'exponential', delay: 2000 },
  removeOnComplete: true,
});

// Worker
conversionQueue.process(async (job) => {
  const data = job.data;
  await Promise.all([
    data.gclid   ? sendGoogleAdsConversion(data) : null,
    data.msclkid ? sendMicrosoftConversion(data) : null,
    data.email   ? upsertHighLevelContact(data)  : null,
  ].filter(Boolean));
});

conversionQueue.on('failed', (job, err) => {
  // Alert: conversion tracking failed for order ${job.data.order_id}
  console.error(err);
});
```

---

## Pillar 5: ROI Calculation & Attribution Reports

### Attribution Models

| Model | Formula | Best For |
|-------|---------|----------|
| **First Touch** | 100% to first touchpoint | Measuring awareness/discovery |
| **Last Touch** | 100% to last touchpoint | Measuring what closed the deal |
| **Linear** | Equal % to all touchpoints | Full-journey valuation |
| **Time Decay** | More % to closer touches | Sales cycles where recency matters |
| **Position-Based** | 40% first + 40% last + 20% middle | Balanced awareness + conversion |

### SQL: First Touch Attribution Report

```sql
-- Which campaign first brought each converted lead?
WITH first_touch AS (
  SELECT DISTINCT ON (c.conversion_id)
    c.conversion_id,
    c.lead_id,
    c.revenue,
    t.campaign_id,
    t.source,
    t.medium,
    t.gclid
  FROM conversions c
  JOIN sessions s ON c.session_id = s.session_id
  JOIN touchpoints t ON t.session_id = s.session_id
  WHERE t.clicked_at <= c.occurred_at
    AND t.clicked_at >= c.occurred_at - INTERVAL '90 days'
  ORDER BY c.conversion_id, t.clicked_at ASC  -- earliest = first touch
)
SELECT
  ft.source,
  ft.medium,
  ft.campaign_id,
  COUNT(*)                          AS leads,
  SUM(ft.revenue)                   AS first_touch_revenue,
  SUM(cdc.cost)                     AS ad_spend,
  ROUND(SUM(ft.revenue) / NULLIF(SUM(cdc.cost), 0), 2) AS roas,
  ROUND(SUM(cdc.cost) / COUNT(*), 2)                    AS cpl
FROM first_touch ft
LEFT JOIN campaign_daily_costs cdc
  ON cdc.campaign_id = ft.campaign_id
  AND cdc.date >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY ft.source, ft.medium, ft.campaign_id
ORDER BY first_touch_revenue DESC;
```

### SQL: Last Touch Attribution Report

```sql
-- Which campaign was last touched before conversion?
WITH last_touch AS (
  SELECT DISTINCT ON (c.conversion_id)
    c.conversion_id,
    c.lead_id,
    c.revenue,
    t.campaign_id,
    t.source,
    t.medium,
    t.keyword
  FROM conversions c
  JOIN sessions s ON c.session_id = s.session_id
  JOIN touchpoints t ON t.session_id = s.session_id
  WHERE t.clicked_at <= c.occurred_at
    AND t.clicked_at >= c.occurred_at - INTERVAL '90 days'
  ORDER BY c.conversion_id, t.clicked_at DESC  -- latest = last touch
)
SELECT
  lt.source,
  lt.medium,
  lt.campaign_id,
  lt.keyword,
  COUNT(*)                          AS leads,
  SUM(lt.revenue)                   AS last_touch_revenue,
  SUM(cdc.cost)                     AS ad_spend,
  ROUND(SUM(lt.revenue) / NULLIF(SUM(cdc.cost), 0), 2) AS roas,
  ROUND(SUM(cdc.cost) / COUNT(*), 2)                    AS cpl
FROM last_touch lt
LEFT JOIN campaign_daily_costs cdc
  ON cdc.campaign_id = lt.campaign_id
  AND cdc.date >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY lt.source, lt.medium, lt.campaign_id, lt.keyword
ORDER BY last_touch_revenue DESC;
```

### SQL: Cost Per Acquisition by Channel

```sql
SELECT
  CASE
    WHEN s.gclid   IS NOT NULL THEN 'Google Ads'
    WHEN s.msclkid IS NOT NULL THEN 'Microsoft Ads'
    WHEN s.fbclid  IS NOT NULL THEN 'Facebook'
    WHEN s.utm_source IS NOT NULL THEN s.utm_source
    ELSE 'Direct/Other'
  END AS channel,
  COUNT(DISTINCT c.conversion_id)                             AS total_leads,
  COUNT(DISTINCT CASE WHEN o.deal_status='won' THEN c.conversion_id END) AS closed_deals,
  SUM(CASE WHEN o.deal_status='won' THEN o.revenue ELSE 0 END) AS won_revenue,
  SUM(cdc.cost)                                               AS ad_spend,
  ROUND(SUM(cdc.cost) / NULLIF(COUNT(DISTINCT c.conversion_id), 0), 2) AS cpa,
  ROUND(SUM(CASE WHEN o.deal_status='won' THEN o.revenue ELSE 0 END)
        / NULLIF(SUM(cdc.cost), 0), 2) AS roas
FROM conversions c
JOIN sessions s ON c.session_id = s.session_id
LEFT JOIN crm_opportunities o ON o.conversion_id = c.conversion_id
LEFT JOIN campaign_daily_costs cdc ON (
  cdc.campaign_id = s.utm_campaign
  AND cdc.date = DATE(c.occurred_at)
)
WHERE c.tenant_id = $1
  AND c.occurred_at >= CURRENT_DATE - INTERVAL '90 days'
GROUP BY 1
ORDER BY ad_spend DESC;
```

### SQL: Linear Multi-Touch Attribution

```sql
-- Distribute revenue equally across all touchpoints in the journey
WITH touches_per_conversion AS (
  SELECT
    c.conversion_id,
    c.revenue,
    t.touchpoint_id,
    t.source,
    t.campaign_id,
    COUNT(*) OVER (PARTITION BY c.conversion_id) AS total_touches
  FROM conversions c
  JOIN sessions s ON c.session_id = s.session_id
  JOIN touchpoints t ON t.session_id = s.session_id
  WHERE t.clicked_at <= c.occurred_at
)
SELECT
  source,
  campaign_id,
  SUM(revenue / total_touches)  AS linear_attributed_revenue,
  COUNT(DISTINCT conversion_id) AS influenced_conversions
FROM touches_per_conversion
GROUP BY source, campaign_id
ORDER BY linear_attributed_revenue DESC;
```

### SQL: HighLevel Pipeline → Expected Value

```sql
-- Map HL pipeline stages to expected revenue
SELECT
  o.deal_stage,
  COUNT(*)                                     AS opportunities,
  ROUND(AVG(CASE WHEN o.deal_status = 'won' THEN o.revenue END), 2) AS avg_deal_size,
  ROUND(100.0 * COUNT(CASE WHEN o.deal_status = 'won' THEN 1 END) / COUNT(*), 1) AS win_rate_pct,
  -- Expected value per open opportunity
  ROUND(
    AVG(CASE WHEN o.deal_status = 'won' THEN o.revenue END) *
    (COUNT(CASE WHEN o.deal_status = 'won' THEN 1 END)::FLOAT / COUNT(*)),
    2
  ) AS expected_value_per_opportunity
FROM crm_opportunities o
WHERE o.tenant_id = $1
GROUP BY o.deal_stage
ORDER BY expected_value_per_opportunity DESC;
```

### Scheduled Reports via pg_cron

```sql
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- Daily: first touch report written to attribution_reports table
SELECT cron.schedule('daily-first-touch', '0 6 * * *', $$
  INSERT INTO attribution_reports (report_date, model, source, campaign_id, leads, revenue, ad_spend, roas)
  SELECT
    CURRENT_DATE - 1,
    'first_touch',
    source, campaign_id,
    COUNT(*), SUM(revenue), SUM(cost),
    ROUND(SUM(revenue) / NULLIF(SUM(cost), 0), 2)
  FROM first_touch_view   -- view wrapping the first-touch CTE above
  JOIN campaign_daily_costs USING (campaign_id)
  WHERE date = CURRENT_DATE - 1
  GROUP BY source, campaign_id;
$$);

-- Weekly: full multi-touch linear report every Monday 7 AM
SELECT cron.schedule('weekly-linear-attr', '0 7 * * 1', $$
  INSERT INTO attribution_reports (report_date, model, source, campaign_id, revenue, ad_spend, roas)
  SELECT CURRENT_DATE - 7, 'linear', source, campaign_id,
         SUM(revenue / total_touches), SUM(cost), ROUND(SUM(revenue/total_touches)/NULLIF(SUM(cost),0),2)
  FROM multi_touch_linear_view
  JOIN campaign_daily_costs USING (campaign_id)
  WHERE date >= CURRENT_DATE - 7
  GROUP BY source, campaign_id;
$$);
```

---

## End-to-End Data Flow

```
[Ad Click: Google/Bing]
       │ GCLID / MSCLKID appended to URL
       ▼
[Landing Page]
   JS snippet fires on <head> load:
   ├── Extracts GCLID, MSCLKID, UTMs from URL
   ├── Stores as cdp_first_touch + cdp_last_touch in localStorage
   ├── Stores cdp_gclid cookie (90-day expiry)
   └── Sends POST /api/session-start → DB: sessions row created
       │
       ▼
[User Browses Multiple Pages]
   Events logged: pageview, clicks, scroll depth
   sessions.page_views incremented
       │
       ▼
[User Fills Contact Form]
   Hidden fields injected: gclid, visitor_id, utm_*
   POST to your backend:
   ├── DB: leads upserted (email, phone, gclid, utms stored)
   ├── DB: conversions row created
   ├── DB: identity_map links visitor_id → lead_id
   └── Events backfilled with lead_id
       │
       ▼
[Server-Side Conversion Fan-Out]  (Edge Function / Queue Worker)
   ├── Google Ads Conversion API ← gclid matched
   ├── Microsoft Ads Offline API ← msclkid matched
   └── HighLevel Contact API     ← email + custom fields (gclid, utms, visitor_id)
       │
       ▼
[HighLevel CRM Pipeline]
   Contact created → stage = "Lead"
   Sales team qualifies → stage = "Qualified"
   Deal closed → stage = "Closed Won" → revenue recorded
   Webhook fires → your DB: crm_opportunities updated
       │
       ▼
[Attribution Reports (pg_cron daily)]
   First Touch:  which campaign first introduced the lead? → ROAS
   Last Touch:   which campaign closed the deal? → ROAS
   CPA by channel: total_spend / closed_deals
   ROAS by keyword: won_revenue / keyword_cost
```

---

## Environment Variables Required

```bash
# Google Ads
GOOGLE_ADS_CUSTOMER_ID=1234567890
GOOGLE_ADS_TOKEN=ya29.xxx           # OAuth2 service account token

# Microsoft Ads
MSFT_ADS_CUSTOMER_ID=987654321
MSFT_ADS_TOKEN=eyJxxx               # OAuth2 Bearer token

# Meta (optional)
META_PIXEL_ID=123456789
META_PAGE_ACCESS_TOKEN=EAABxxx

# HighLevel
GHL_API_KEY=eyJxxx                  # Location API key
GHL_LOCATION_ID=abc123
GHL_WEBHOOK_SECRET=whsec_xxx

# Supabase
SUPABASE_URL=https://xxx.supabase.co
SUPABASE_ANON_KEY=eyJxxx
SUPABASE_SERVICE_ROLE_KEY=eyJxxx   # Backend only — bypasses RLS

# Redis (for BullMQ queue)
REDIS_HOST=localhost
REDIS_PORT=6379
```

---

## Technology Stack Recommendation

| Layer | Choice | Reason |
|-------|--------|--------|
| Database | PostgreSQL via Supabase | RLS, Realtime, Edge Functions built-in |
| Events table | Partitioned by month + BRIN index | Scale to billions of rows |
| JSONB | Event properties only | Flexibility without sacrificing query speed on core fields |
| Edge Function runtime | Supabase Edge (Deno) or Vercel Edge | First-party, low latency, no cold start penalty |
| Job queue | BullMQ (Redis) or Supabase pgmq | Reliable delivery with retries |
| Frontend tracking | Vanilla JS snippet (no external CDN) | Avoids ad blocker lists |
| Identity graph | PostgreSQL recursive CTE | No separate graph DB needed at this scale |
| Reporting | pg_cron + materialized views | Reports run inside DB, no extra infra |
