// Phase 5 — Supabase Edge Function (Deno runtime)
// Full fan-out implementation to Google Ads API, Microsoft Ads, Meta CAPI, and HighLevel
// will be written during Phase 5 implementation.

import { serve } from 'https://deno.land/std@0.168.0/http/server.ts';

serve(async (_req) => {
  return new Response(
    JSON.stringify({ error: 'Not yet implemented — Phase 5' }),
    { status: 501, headers: { 'Content-Type': 'application/json' } }
  );
});
