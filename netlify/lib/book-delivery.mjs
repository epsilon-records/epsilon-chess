import { bookEmail } from './book-email.mjs';
import { localizePath } from './i18n.mjs';
import { validSignature } from './kit-signature.mjs';
import { sendEmail } from './resend.mjs';

export const BOOK_FORM_ID = 10360724;
// Kit gives up on a response after 10 seconds.
const BUDGET_MS = 8000;
// Longer than one invocation can run, shorter than Kit's first retry at 30 seconds.
const CLAIM_MS = 20_000;

export const DELIVERY_URL = /^https:\/\/epsilonchess\.org\/book\/#[\w-]{43}$/;
const EMAIL = /^[^\s@<>,;:"()[\]\\]+@[^\s@<>,;:"()[\]\\]+\.[^\s@<>,;:"()[\]\\]+$/;

const reply = (status, text) =>
  new Response(text, { status, headers: { 'cache-control': 'no-store' } });

function parseEvent(event) {
  const subscriber = event?.data?.subscriber;
  const at = Date.parse(event?.created);
  if (!Number.isSafeInteger(subscriber?.id) || subscriber.id <= 0 || Number.isNaN(at)) return null;
  return {
    type: event.type,
    at,
    id: subscriber.id,
    email: subscriber.email_address,
    active: subscriber.state === 'active',
    formId: event.data.form?.id,
  };
}

// A replay must never roll back a newer signup or activation.
async function recordLatest(store, key, at) {
  for (let attempt = 0; attempt < 4; attempt++) {
    const current = await store.getWithMetadata(key, { type: 'json' });
    if (current && current.data.at >= at) return current.data.at === at;
    const condition = current ? { onlyIfMatch: current.etag } : { onlyIfNew: true };
    if ((await store.setJSON(key, { at }, condition)).modified) return true;
  }
  throw new Error('Concurrent event updates');
}

// Other forms share this Kit account and `subscriber.activated` does not name the form, so the book
// needs both facts: the reader joined the book form, and is confirmed. The events can arrive in either
// order. Each one is stored before the other is read, so concurrent deliveries cannot both miss.
async function isConfirmedBookReader({ type, at, id, active, formId }, store) {
  if (type === 'subscriber.subscribed_to_form') {
    if (formId !== BOOK_FORM_ID) return false;
    if (!(await recordLatest(store, `joined/${id}`, at))) return false;
    if (active) return true;
    const activated = await store.get(`activated/${id}`, { type: 'json' });
    // An activation from before this signup does not confirm it.
    return activated !== null && activated.at >= at;
  }
  if (type === 'subscriber.activated' && active) {
    if (!(await recordLatest(store, `activated/${id}`, at))) return false;
    const joined = await store.get(`joined/${id}`, { type: 'json' });
    return joined !== null && at >= joined.at;
  }
  return false;
}

// Only one invocation at a time may send to a subscriber. Keep the initial timestamp through every retry.
// It keeps the first language too, because Resend rejects a retry whose content changed.
async function claim(key, store, now, locale) {
  const at = now();
  const value = { status: 'sending', at, firstAt: at, locale };
  const created = await store.setJSON(key, value, { onlyIfNew: true });
  if (created.modified) return { etag: created.etag, firstAt: at, locale };
  const current = await store.getWithMetadata(key, { type: 'json' });
  if (current?.data.status === 'sent') return 'sent';
  if (current?.data.status === 'rejected') return 'rejected';
  if (!current || (current.data.status === 'sending' && now() - current.data.at < CLAIM_MS))
    return 'busy';
  value.firstAt = current.data.firstAt ?? current.data.at;
  value.locale = current.data.locale ?? 'en';
  // Leave time for the complete invocation before Resend forgets the key.
  if (at + BUDGET_MS >= value.firstAt + 86_400_000) return 'expired';
  const taken = await store.setJSON(key, value, { onlyIfMatch: current.etag });
  return taken.modified
    ? { etag: taken.etag, firstAt: value.firstAt, locale: value.locale }
    : 'busy';
}

// Returns true when Kit should deliver the event again.
export async function deliver(
  { id, email, locale = 'en' },
  { store, env, deadline, log, now, fetch, sleep },
) {
  const fields = { subscriberId: id };
  if (typeof email !== 'string' || email.length > 254 || !EMAIL.test(email)) {
    log('error', 'book_email_failed_permanently', { ...fields, error: 'invalid_address' });
    return false;
  }
  const key = `delivery/${id}`;
  const claimed = await claim(key, store, now, locale);
  if (claimed === 'rejected') return false;
  if (claimed === 'sent') {
    log('info', 'book_email_already_sent', fields);
    return false;
  }
  if (claimed === 'expired') {
    log('error', 'book_email_needs_review', fields);
    return false;
  }
  if (claimed === 'busy') {
    log('info', 'book_email_in_progress', fields);
    return true;
  }
  // The key covers a crash between Resend accepting the email and the 'sent' record below.
  const { outcome, ...detail } = await sendEmail(
    {
      ...bookEmail(
        env.BOOK_DELIVERY_URL.replace('/book/', localizePath('/book/', claimed.locale)),
        claimed.locale,
      ),
      to: [email],
    },
    {
      apiKey: env.NEWSLETTER_RESEND_API_KEY,
      idempotencyKey: `chess-made-simple/${id}`,
      deadline,
      now,
      fetch,
      sleep,
      onRetry: (failure) => log('warn', 'book_email_retrying', { ...fields, ...failure }),
    },
  );
  if (outcome === 'sent' || outcome === 'duplicate') {
    // 'duplicate': Resend already took this key with different copy, for example across a deploy.
    log(
      outcome === 'sent' ? 'info' : 'warn',
      outcome === 'sent' ? 'book_email_sent' : 'book_email_duplicate',
      { ...fields, ...detail },
    );
    await store.setJSON(key, { status: 'sent', at: now(), emailId: detail.emailId });
    return false;
  }
  log(
    'error',
    outcome === 'rejected' ? 'book_email_failed_permanently' : 'book_email_failed_will_retry',
    { ...fields, ...detail, reason: outcome },
  );
  await store.setJSON(
    key,
    {
      status: outcome === 'rejected' ? 'rejected' : 'failed',
      firstAt: claimed.firstAt,
      locale: claimed.locale,
      at: now(),
      error: detail.error,
    },
    { onlyIfMatch: claimed.etag },
  );
  return outcome !== 'rejected';
}

const consoleLog = (level, event, fields = {}) =>
  console[level](JSON.stringify({ event, ...fields }));

export async function handleKitWebhook(
  request,
  { store, env, log = consoleLog, now = Date.now, fetch, sleep },
) {
  const deadline = now() + BUDGET_MS;
  const missing = ['KIT_WEBHOOK_SECRET', 'NEWSLETTER_RESEND_API_KEY', 'BOOK_DELIVERY_URL'].filter(
    (name) => !env[name],
  );
  if (!missing.includes('BOOK_DELIVERY_URL') && !DELIVERY_URL.test(env.BOOK_DELIVERY_URL))
    missing.push('BOOK_DELIVERY_URL (malformed)');
  if (missing.length) {
    log('error', 'book_delivery_misconfigured', { missing });
    return reply(503, 'Not configured');
  }
  const rawBody = Buffer.from(await request.arrayBuffer());
  if (
    !validSignature(rawBody, request.headers.get('x-kit-signature'), env.KIT_WEBHOOK_SECRET, now())
  ) {
    log('warn', 'kit_signature_rejected');
    return reply(401, 'Invalid signature');
  }
  let events;
  try {
    ({ events } = JSON.parse(rawBody.toString('utf8')));
  } catch {
    // Invalid JSON is rejected below.
  }
  if (!Array.isArray(events)) {
    log('error', 'kit_payload_invalid');
    return reply(400, 'Invalid payload');
  }

  let retry = false;
  for (const raw of events) {
    const event = parseEvent(raw);
    if (!event) {
      log('error', 'kit_event_invalid');
      continue;
    }
    // Stop early in a large batch. Kit resends all of it and finished readers are skipped.
    if (now() >= deadline) {
      log('warn', 'kit_batch_unfinished', { subscriberId: event.id });
      retry = true;
      break;
    }
    try {
      if (await isConfirmedBookReader(event, store)) {
        retry = (await deliver(event, { store, env, deadline, log, now, fetch, sleep })) || retry;
      } else {
        log('info', 'kit_event_ignored', { subscriberId: event.id });
      }
    } catch (cause) {
      log('error', 'book_delivery_error', { subscriberId: event.id, error: cause?.name });
      retry = true;
    }
  }
  return retry ? reply(503, 'Retry later') : reply(200, 'OK');
}
