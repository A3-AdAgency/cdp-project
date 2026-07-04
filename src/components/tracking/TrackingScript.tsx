'use client';

import Script from 'next/script';

// Inline script — runs after page is interactive, non-blocking (no LCP impact)
const TRACKING_SCRIPT = `
(function() {
  'use strict';
  try {
    // 1. Read visitor_id from localStorage (mirrors the HttpOnly cookie)
    var vid = localStorage.getItem('cdp_visitor_id');
    if (!vid) {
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
      // 3. First-touch: write only once per visitor (never overwritten)
      if (!localStorage.getItem('cdp_first_touch')) {
        localStorage.setItem('cdp_first_touch', JSON.stringify(params));
      }
      // 4. Last-touch: always overwritten on every ad click
      localStorage.setItem('cdp_last_touch', JSON.stringify(params));

      // 5. Store click IDs with 90-day expiry
      ['gclid', 'msclkid', 'fbclid'].forEach(function(k) {
        if (params[k]) {
          var exp = new Date();
          exp.setDate(exp.getDate() + 90);
          localStorage.setItem('cdp_' + k, JSON.stringify({
            value: params[k], expiresAt: exp.toISOString()
          }));
        }
      });
    }

    // 6. Fire session-start (async, non-blocking via keepalive)
    var sessionKey = 'cdp_session_id';
    var existingSession = sessionStorage.getItem(sessionKey);
    if (!existingSession) {
      var payload = {
        visitor_id:  vid,
        entry_url:   window.location.href,
        referrer:    document.referrer,
        fingerprint: null, // filled async by FingerprintJS after load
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

    // 7. Form hidden field injection — inject tracking data before submission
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
