import { createHmac, timingSafeEqual } from 'node:crypto';

const TOLERANCE_SECONDS = 300;

// X-Kit-Signature: t=<unix seconds>,v1=<hex>[,v1=<hex>]. Two v1 entries appear during secret rotation.
// https://developers.kit.com/webhooks/verifying-signatures
export function validSignature(rawBody, header, secret, now = Date.now()) {
  if (!secret || !header) return false;
  const parts = header.split(',').map((part) => part.trim());
  const timestamp = parts.find((part) => part.startsWith('t='))?.slice(2);
  if (!/^\d{1,12}$/.test(timestamp ?? '')) return false;
  if (Math.abs(now / 1000 - Number(timestamp)) > TOLERANCE_SECONDS) return false;
  const expected = createHmac('sha256', secret).update(`${timestamp}.`).update(rawBody).digest();
  return parts.some(
    (part) =>
      /^v1=[0-9a-f]{64}$/i.test(part) &&
      timingSafeEqual(Buffer.from(part.slice(3), 'hex'), expected),
  );
}
