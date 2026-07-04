// Phase 5 — HighLevel webhook receiver
export async function POST() {
  return new Response(JSON.stringify({ error: 'Not yet implemented' }), {
    status: 501,
    headers: { 'Content-Type': 'application/json' },
  });
}
