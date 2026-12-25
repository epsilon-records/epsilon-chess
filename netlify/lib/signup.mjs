import {
  createCipheriv,
  createDecipheriv,
  createHmac,
  randomBytes,
  timingSafeEqual,
} from 'node:crypto';
import { deliver, DELIVERY_URL } from './book-delivery.mjs';
import { confirmationEmail } from './book-email.mjs';
import { localizePath, matchLocale, requestLocale, t } from './i18n.mjs';
import { sendEmail } from './resend.mjs';
import { ALERT_LOOKBACK, alertOnLimit, HOUR as hour, SIGNUP_LIMIT } from './signup-alert.mjs';

const origin = 'https://epsilonchess.org';
// Exact origins whose book form may post a signup. Confirmation accepts only our own.
const signupOrigins = [origin, 'https://chessmadesimple.org'];
const json = { type: 'json' };
const mac = (env, value) => createHmac('sha256', env.BOOK_SIGNUP_SECRET).update(value).digest();
const token = (env, id) => id + '.' + mac(env, 'confirm/' + id).toString('base64url');

// Names of missing or malformed settings, never their values.
function missingSettings(env) {
  const valid = {
    BOOK_DELIVERY_MODE: env.BOOK_DELIVERY_MODE === 'poll',
    NEWSLETTER_KIT_API_KEY: env.NEWSLETTER_KIT_API_KEY,
    NEWSLETTER_RESEND_API_KEY: env.NEWSLETTER_RESEND_API_KEY,
    BOOK_DELIVERY_URL: DELIVERY_URL.test(env.BOOK_DELIVERY_URL),
    BOOK_SIGNUP_SECRET: /^[A-Za-z0-9_-]{43}$/.test(env.BOOK_SIGNUP_SECRET ?? ''),
  };
  return Object.keys(valid).filter((name) => !valid[name]);
}

// Only queued jobs need an address. Bind each ciphertext to its random job ID.
function seal(env, id, email) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', mac(env, 'address'), iv);
  cipher.setAAD(Buffer.from(id));
  const body = Buffer.concat([cipher.update(email), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), body]).toString('base64');
}

function open(env, id, encrypted) {
  const bytes = Buffer.from(encrypted, 'base64');
  const cipher = createDecipheriv('aes-256-gcm', mac(env, 'address'), bytes.subarray(0, 12));
  cipher.setAAD(Buffer.from(id));
  cipher.setAuthTag(bytes.subarray(12, 28));
  return Buffer.concat([cipher.update(bytes.subarray(28)), cipher.final()]).toString();
}

// One bounded, atomically replaced rolling window. Reject contention rather than over-send.
async function admit({ store, env, now, ip }, email) {
  const address = mac(env, 'email/' + email).toString('hex');
  const client = mac(env, 'ip/' + ip).toString('hex');
  for (let i = 0; i < 4; i++) {
    const old = await store.getWithMetadata('signup-window', json);
    const at = now();
    const kept = (old?.data ?? []).filter((x) => at - x.at < hour + ALERT_LOOKBACK);
    const recent = kept.filter((x) => at - x.at < hour);
    const same = recent.filter((x) => x.address === address);
    if (same.some((x) => at - x.at < 600000) || same.length >= 3) return 'duplicate';
    if (recent.length >= SIGNUP_LIMIT || recent.filter((x) => x.client === client).length >= 10)
      return 'limited';
    kept.push({ at, client, address });
    const result = await store.setJSON(
      'signup-window',
      kept,
      old ? { onlyIfMatch: old.etag } : { onlyIfNew: true },
    );
    if (result.modified) return 'ok';
  }
  return 'limited';
}

async function subscriber(ctx, email, create = false) {
  const url = new URL('https://api.kit.com/v4/subscribers');
  if (!create) url.search = new URLSearchParams({ status: 'all', email_address: email });
  const response = await ctx.fetch(url, {
    method: create ? 'POST' : 'GET',
    redirect: 'error',
    headers: {
      'X-Kit-Api-Key': ctx.env.NEWSLETTER_KIT_API_KEY,
      'Content-Type': 'application/json',
    },
    body: create ? JSON.stringify({ email_address: email, state: 'active' }) : undefined,
    signal: AbortSignal.timeout(4000),
  });
  if (!response.ok) throw new Error('kit');
  const body = await response.json();
  if (
    !create &&
    Array.isArray(body.subscribers) &&
    body.subscribers.length === 0 &&
    body.pagination?.has_next_page === false
  )
    return null;
  const row = create ? body.subscriber : body.subscribers?.length === 1 && body.subscribers[0];
  if (
    !Number.isSafeInteger(row?.id) ||
    row.id <= 0 ||
    row.email_address?.toLowerCase() !== email ||
    !row.state
  )
    throw new Error('kit');
  return row;
}

const eligible = (row) => !row || ['active', 'inactive'].includes(row.state);

async function processJob(ctx, id) {
  const { store, env, log, now } = ctx;
  const key = 'signup/' + id;
  const current = await store.getWithMetadata(key, json);
  if (!current) return;
  const job = current.data;
  if (job.next > now()) return;
  if (job.expires <= now()) {
    if (job.phase === 'confirmed') log('error', 'signup_sync_expired');
    if (job.phase === 'request') log('error', 'confirmation_expired_unsent');
    // A confirmation can extend retention concurrently. Claim before removing.
    const expired = await store.setJSON(
      key,
      { phase: 'expired', expires: 0 },
      { onlyIfMatch: current.etag },
    );
    if (expired.modified) await store.delete(key);
    return;
  }
  const claimed = await store.setJSON(
    key,
    { ...job, next: now() + 90000, leased: true },
    { onlyIfMatch: current.etag },
  );
  if (!claimed.modified) return;
  const save = (data) => store.setJSON(key, data, { onlyIfMatch: claimed.etag });
  const finish = async () => {
    if ((await save({ phase: 'done', expires: 0 })).modified) await store.delete(key);
  };
  try {
    const email = open(env, id, job.encrypted);
    let row = await subscriber(ctx, email);
    if (!eligible(row) || (job.kitId && row?.id !== job.kitId)) {
      log('info', 'signup_suppressed');
      return await finish();
    }
    const deadline = now() + 8000;
    if (job.phase === 'request') {
      const link =
        origin + localizePath('/book/confirm/', job.locale ?? 'en') + '#' + token(env, id);
      const result = await sendEmail(
        { ...confirmationEmail(link, job.locale), to: [email] },
        {
          ...ctx,
          deadline,
          apiKey: env.NEWSLETTER_RESEND_API_KEY,
          idempotencyKey: 'confirm/' + id,
          onRetry: () => log('warn', 'confirmation_retry'),
        },
      );
      if (result.outcome === 'rejected') {
        log('error', 'confirmation_rejected');
        return await finish();
      }
      if (!['sent', 'duplicate'].includes(result.outcome)) throw new Error('resend');
      await save({ ...job, kitId: row?.id, phase: 'waiting', next: job.expires });
      log('info', 'confirmation_accepted');
      return;
    }
    if (job.phase !== 'confirmed') return;
    // Kit upsert cannot change an existing state. Never enroll via Kit forms.
    if (!row) row = await subscriber(ctx, email, true);
    if (!eligible(row)) return await finish();
    const consent = { at: job.confirmed, source: 'chess-book-v1', requested: job.created };
    await store.setJSON('consent/' + row.id, consent, { onlyIfNew: true });
    if (row.state === 'inactive') {
      await store.setJSON('review/' + row.id, consent, { onlyIfNew: true });
      log('warn', 'signup_inactive_review');
    }
    if (await deliver({ id: row.id, email, locale: job.locale }, { ...ctx, deadline }))
      throw new Error('delivery');
    await finish();
  } catch {
    const attempts = (job.attempts ?? 0) + 1;
    await save({
      ...job,
      attempts,
      next: Math.min(job.expires, now() + Math.min(hour, 60000 * 2 ** attempts)),
    });
    log('error', 'signup_retry_queued');
  }
}

const reply = (status, text = '') =>
  new Response(text, {
    status,
    headers: { 'cache-control': 'no-store', 'content-type': 'text/plain; charset=utf-8' },
  });
const redirect = (path, locale) =>
  new Response(null, {
    status: 303,
    headers: { location: origin + localizePath(path, locale), 'cache-control': 'no-store' },
  });
const say = (status, key, locale, params) => reply(status, t(locale, 'api', key, params));

export async function signup(request, ctx) {
  const { store, env, now, log } = ctx;
  const missing = missingSettings(env);
  if (missing.length) {
    // Check mode is a deliberate stop.
    if (env.BOOK_DELIVERY_MODE !== 'check') log('error', 'signup_misconfigured', { missing });
    return say(503, 'signupUnavailable', requestLocale(request));
  }
  const path = new URL(request.url).pathname.replace(/^\/api\/v1(?=\/)/, '/api');
  const origins = path === '/api/book-signup' ? signupOrigins : [origin];
  if (
    request.method !== 'POST' ||
    !origins.includes(request.headers.get('origin')) ||
    request.headers.get('content-type')?.split(';')[0] !== 'application/x-www-form-urlencoded'
  )
    return reply(403);
  if (Number(request.headers.get('content-length')) > 1024) return reply(413);
  const body = await request.text();
  if (body.length > 1024) return reply(413);
  const fields = new URLSearchParams(body);
  const locale = requestLocale(request, fields);
  const inbox = () => redirect('/book/check-email/', locale);
  const invalid = () =>
    say(400, 'invalidLink', locale, {
      url: 'epsilonchess.org' + (locale === 'en' ? '' : '/' + locale + '/'),
    });
  if (path === '/api/book-confirm') {
    const proof = fields.get('token') ?? '';
    if (!/^[\w-]{32}\.[\w-]{43}$/.test(proof) || fields.get('consent') !== 'yes') return invalid();
    const id = proof.slice(0, 32);
    if (!timingSafeEqual(Buffer.from(proof), Buffer.from(token(env, id)))) return invalid();
    const key = 'signup/' + id;
    const record = await store.getWithMetadata(key, json);
    const at = now();
    if (!record || !['request', 'waiting'].includes(record.data.phase) || record.data.expires <= at)
      return invalid();
    const job = {
      ...record.data,
      phase: 'confirmed',
      confirmed: at,
      next: at,
      expires: at + 24 * hour,
      attempts: 0,
      // The book email follows the page the reader confirmed on.
      locale: matchLocale(fields.get('locale')) ?? record.data.locale,
    };
    if (!(await store.setJSON(key, job, { onlyIfMatch: record.etag })).modified) return invalid();
    await processJob(ctx, id);
    return redirect('/book/confirmed/', job.locale ?? locale);
  }
  if (fields.get('website')) return inbox();
  const email = (fields.get('email_address') ?? '').trim().toLowerCase();
  if (email.length > 254 || !/^[a-z0-9_+.'%-]+@[a-z0-9.-]+\.[a-z]{2,63}$/.test(email))
    return say(400, 'invalidEmail', locale);
  const allowed = await admit(ctx, email);
  if (allowed === 'limited') return say(429, 'limited', locale);
  if (allowed === 'duplicate') return inbox();
  const id = randomBytes(16).toString('hex');
  const created = now();
  const job = {
    created,
    expires: created + 12 * hour,
    next: created,
    phase: 'request',
    encrypted: seal(env, id, email),
    locale,
  };
  await store.setJSON('signup/' + id, job, { onlyIfNew: true });
  await processJob(ctx, id);
  return inbox();
}

export async function drain(ctx) {
  const missing = missingSettings(ctx.env);
  if (missing.length) {
    if (ctx.env.BOOK_DELIVERY_MODE === 'poll')
      ctx.log('error', 'signup_misconfigured', { missing });
    return;
  }
  const until = ctx.now() + 10000;
  const window = await ctx.store.getWithMetadata('signup-window', json);
  if (window) await alertOnLimit(window.data, ctx);
  if (window?.data.length && window.data.every((x) => ctx.now() - x.at >= hour)) {
    await ctx.store.setJSON('signup-window', [], { onlyIfMatch: window.etag });
  }
  const keys = (await ctx.store.list({ prefix: 'signup/' })).blobs.map((x) => x.key).sort();
  const cursor = await ctx.store.get('signup-cursor');
  const index = keys.findIndex((key) => key > (cursor ?? ''));
  let last;
  for (const key of keys.slice(Math.max(index, 0))) {
    if (ctx.now() >= until) break;
    await processJob(ctx, key.slice('signup/'.length));
    last = key;
  }
  if (last) await ctx.store.set('signup-cursor', last);
}
