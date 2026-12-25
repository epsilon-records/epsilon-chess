import { sendEmail } from './resend.mjs';

export const HOUR = 3600000;
export const SIGNUP_LIMIT = 500;
// The signup window keeps entries this much longer than an hour, so a peak between two runs of the
// five-minute retry function is still visible here.
export const ALERT_LOOKBACK = 600000;

// Fixed text: a retry must match its idempotency key, and nothing about a reader can leak.
const ALERTS = [
  {
    kind: 'warning',
    threshold: SIGNUP_LIMIT * 0.8,
    subject: 'Chess Made Simple: book signups at 80% of the hourly limit',
    text: `Book signups reached ${SIGNUP_LIMIT * 0.8} within an hour. The limit is ${SIGNUP_LIMIT}, for epsilonchess.org and chessmadesimple.org together. After that, new readers are asked to try again in an hour.`,
  },
  {
    kind: 'limit',
    threshold: SIGNUP_LIMIT,
    subject: 'Chess Made Simple: hourly book signup limit reached',
    text: `Book signups reached the limit of ${SIGNUP_LIMIT} within an hour, for epsilonchess.org and chessmadesimple.org together. New readers are asked to try again in an hour until older signups pass the hour. They are not queued.`,
  },
];

// True if a signup since `since` was at least the `threshold`th within its own hour.
function reached(times, threshold, since) {
  return times.some(
    (at, i) => at > since && i + 1 >= threshold && at - times[i + 1 - threshold] < HOUR,
  );
}

async function alertOnce(alert, times, { store, env, fetch, sleep, now, log }, deadline) {
  const key = 'alert/' + alert.kind;
  const old = await store.getWithMetadata(key, { type: 'json' });
  const fresh = old && now() - old.data.at < HOUR;
  if (fresh && old.data.sent) return;
  // An unsent alert keeps its time, and so its idempotency key, until it is an hour old.
  if (
    !fresh &&
    !reached(times, alert.threshold, Math.max(now() - ALERT_LOOKBACK, old?.data.at ?? 0))
  )
    return;
  const at = fresh ? old.data.at : now();
  const claimed = await store.setJSON(
    key,
    { at, sent: false },
    old ? { onlyIfMatch: old.etag } : { onlyIfNew: true },
  );
  if (!claimed.modified) return;
  if (!fresh) log('error', 'signup_alert_' + alert.kind);
  const { outcome } = await sendEmail(
    {
      from: 'Epsilon Chess <chess@madebyepsilon.com>',
      to: ['nate@epsilonchess.org'],
      subject: alert.subject,
      text: alert.text,
    },
    {
      apiKey: env.NEWSLETTER_RESEND_API_KEY,
      idempotencyKey: `signup-alert/${alert.kind}/${at}`,
      deadline,
      fetch,
      sleep,
      now,
    },
  );
  if (outcome === 'sent' || outcome === 'duplicate')
    await store.setJSON(key, { at, sent: true }, { onlyIfMatch: claimed.etag });
  else log('error', 'signup_alert_failed');
}

// Runs in the scheduled retry function, never in a reader's request. Never throws.
export async function alertOnLimit(entries, ctx) {
  const times = entries.map((x) => x.at).sort((a, b) => a - b);
  const deadline = ctx.now() + 4000;
  await Promise.all(
    ALERTS.map((alert) =>
      alertOnce(alert, times, ctx, deadline).catch(() => ctx.log('error', 'signup_alert_failed')),
    ),
  );
}
