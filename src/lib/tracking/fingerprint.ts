import FingerprintJS from '@fingerprintjs/fingerprintjs';

let cachedFingerprint: string | null = null;

export async function getDeviceFingerprint(): Promise<string> {
  if (cachedFingerprint) return cachedFingerprint;
  const fp = await FingerprintJS.load();
  const result = await fp.get();
  cachedFingerprint = result.visitorId;
  return result.visitorId;
}

// Pro-Ready Note: to upgrade to FingerprintJS Pro, replace the import with
// @fingerprintjs/fingerprintjs-pro and add apiKey to FingerprintJS.load({ apiKey: '...' }).
// No other code changes needed.
