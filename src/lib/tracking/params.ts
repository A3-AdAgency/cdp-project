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
  return !!(
    params.gclid || params.msclkid || params.fbclid ||
    params.utm_source || params.utm_medium || params.utm_campaign
  );
}

// Store a click ID with 90-day expiry in localStorage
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
