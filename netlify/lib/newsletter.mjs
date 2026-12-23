import {
  createCipheriv,
  createDecipheriv,
  createHmac,
  randomBytes,
  timingSafeEqual,
} from 'node:crypto';
import { localizePath, matchLocale, requestLocale, t } from './i18n.mjs';
import { sendEmail } from './resend.mjs';
import { confirmationEmail, welcomeEmail, DEFAULT_REPLY_TO } from './newsletter-email.mjs';

export const FORM_ID = 10360724;
export const STORE_NAME = 'chess-newsletter';

const origin = 'https://epsilonchess.org';
const hour = 3600000;
const day = 24 * hour;
const json = { type: 'json' };
const EMAIL = /^[a-z0-9_+.'%-]+@[a-z0-9.-]+\.[a-z]{2,63}$/;
const SECRET = /^[A-Za-z0-9_-]{43}$/;
const TAG = /^[1-9]\d*$/;
const TOKEN = /^[\da-f]{32}\.[A-Za-z0-9_-]{43}$/;

const mac = (env, value) =>
  createHmac('sha256', env.CHESS_NEWSLETTER_SIGNUP_SECRET).update(value).digest();
const token = (env, id, purpose) => id + '.' + mac(env, purpose + '/' + id).toString('base64url');
const confirmToken = (env, id) => token(env, id, 'confirm');
const stopToken = (env, id) => token(env, id, 'stop');

function replyTo(env) {
  const value = env.CHESS_NEWSLETTER_REPLY_TO;
  if (value === undefined || value === '') return DEFAULT_REPLY_TO;
  if (typeof value !== 'string' || value.length > 254 || !EMAIL.test(value)) return null;
  return value;
}

function baseConfigured(env) {
  return Boolean(
    env.CHESS_NEWSLETTER_KIT_API_KEY &&
    env.CHESS_NEWSLETTER_RESEND_API_KEY &&
    SECRET.test(env.CHESS_NEWSLETTER_SIGNUP_SECRET ?? '') &&
    TAG.test(env.CHESS_NEWSLETTER_TAG_ID ?? '') &&
    replyTo(env),
  );
}

export function mode(env) {
  return env.CHESS_NEWSLETTER_MODE;
}

export function publicOpen(env) {
  return mode(env) === 'public' && baseConfigured(env);
}

export function stopConfigured(env) {
  return (
    SECRET.test(env.CHESS_NEWSLETTER_SIGNUP_SECRET ?? '') &&
    Boolean(env.CHESS_NEWSLETTER_KIT_API_KEY)
  );
}

function sendsAllowed(env) {
  return baseConfigured(env) && ['public', 'controlled', 'drain'].includes(mode(env));
}

function allowedRecipient(env, email) {
  const current = mode(env);
  if (current === 'public' || current === 'drain') return true;
  if (current === 'controlled') {
    const test = (env.CHESS_NEWSLETTER_TEST_ADDRESS ?? '').trim().toLowerCase();
    return test.length > 0 && email === test;
  }
  return false;
}

function verifyToken(env, proof, purpose) {
  if (typeof proof !== 'string' || !TOKEN.test(proof)) return null;
  const id = proof.slice(0, 32);
  const expected = mac(env, purpose + '/' + id).toString('base64url');
  const actual = proof.slice(33);
  return actual.length === expected.length &&
    timingSafeEqual(Buffer.from(actual), Buffer.from(expected))
    ? id
    : null;
}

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

const emailHash = (env, email) => mac(env, 'email/' + email).toString('hex');

// Kit V4: the form is read-only here. Adding someone through the form API would make Kit send its own
// confirmation and could trigger other automations, so the dedicated tag marks this audience.
function kit(ctx) {
  const { env, fetch } = ctx;
  const tagId = env.CHESS_NEWSLETTER_TAG_ID;
  async function call(path, method = 'GET', body, missing = false) {
    const response = await fetch('https://api.kit.com/v4' + path, {
      method,
      redirect: 'error',
      signal: AbortSignal.timeout(4000),
      headers: {
        'X-Kit-Api-Key': env.CHESS_NEWSLETTER_KIT_API_KEY,
        'Content-Type': 'application/json',
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (missing && response.status === 404) return null;
    if (!response.ok) throw new Error('kit');
    return response.status === 204 ? {} : response.json();
  }
  function person(row, address) {
    if (
      !Number.isSafeInteger(row?.id) ||
      row.id <= 0 ||
      !row.state ||
      (address && row.email_address?.toLowerCase() !== address)
    )
      throw new Error('kit');
    return row;
  }
  async function includes(path, field, id) {
    let after = '';
    for (let page = 0; page < 5; page++) {
      const body = await call(path + (after ? '&after=' + encodeURIComponent(after) : ''));
      if (!Array.isArray(body[field]) || typeof body.pagination?.has_next_page !== 'boolean')
        throw new Error('kit');
      if (body[field].some((row) => String(row.id) === String(id))) return true;
      if (!body.pagination.has_next_page) return false;
      after = body.pagination.end_cursor;
      if (!after) throw new Error('kit');
    }
    throw new Error('kit');
  }
  async function onForm(row) {
    const at = Date.parse(row.created_at);
    if (!Number.isFinite(at)) throw new Error('kit');
    const date = (offset) => new Date(at + offset * day).toISOString().slice(0, 10);
    const query = new URLSearchParams({
      status: 'all',
      per_page: '1000',
      created_after: date(-2),
      created_before: date(2),
      slim: 'true',
    });
    return includes('/forms/' + FORM_ID + '/subscribers?' + query, 'subscribers', row.id);
  }
  const tagged = (row) => includes('/subscribers/' + row.id + '/tags?per_page=1000', 'tags', tagId);
  return {
    async find(address) {
      const query = new URLSearchParams({ status: 'all', email_address: address });
      const { subscribers, pagination } = await call('/subscribers?' + query);
      if (
        !Array.isArray(subscribers) ||
        subscribers.length > 1 ||
        pagination?.has_next_page !== false
      )
        throw new Error('kit');
      return subscribers.length ? person(subscribers[0], address) : null;
    },
    async get(id) {
      const body = await call('/subscribers/' + id, 'GET', undefined, true);
      return body && person(body.subscriber);
    },
    async create(address) {
      return person(
        (await call('/subscribers', 'POST', { email_address: address, state: 'active' }))
          .subscriber,
        address,
      );
    },
    tagged,
    onForm,
    listed: async (row) => (await tagged(row)) || (await onForm(row)),
    tag: (id) => call('/tags/' + tagId + '/subscribers/' + id, 'POST', {}),
    untag: (id) => call('/tags/' + tagId + '/subscribers/' + id, 'DELETE', undefined, true),
    unsubscribe: (id) => call('/subscribers/' + id + '/unsubscribe', 'POST', undefined, true),
  };
}

function messageFor(ctx, kind, id, email, locale = 'en') {
  const stopPage =
    origin + localizePath('/newsletter/unsubscribe/', locale) + '#' + stopToken(ctx.env, id);
  const oneClick = origin + '/api/v1/newsletter-stop?token=' + stopToken(ctx.env, id);
  const headers = {
    'List-Unsubscribe': '<' + oneClick + '>',
    'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
  };
  if (kind === 'confirm') {
    const link =
      origin + localizePath('/newsletter/confirm/', locale) + '#' + confirmToken(ctx.env, id);
    return {
      message: {
        ...confirmationEmail(link, stopPage, replyTo(ctx.env), locale),
        to: [email],
        headers,
      },
      key: 'chess-newsletter/' + id + '/confirm',
      label: 'confirmation',
    };
  }
  return {
    message: { ...welcomeEmail(stopPage, replyTo(ctx.env), locale), to: [email], headers },
    key: 'chess-newsletter/' + id + '/welcome',
    label: 'welcome',
  };
}

async function blocked(ctx, hash) {
  return (await ctx.store.get('blocked/' + hash)) !== null;
}

function memberRecord(ctx, id) {
  return ctx.store.getWithMetadata('member/' + id, json);
}

async function saveMember(ctx, id, value) {
  for (let attempt = 0; attempt < 4; attempt++) {
    const current = await memberRecord(ctx, id);
    const condition = current ? { onlyIfMatch: current.etag } : { onlyIfNew: true };
    const merged = current ? { ...current.data, ...value } : value;
    const result = await ctx.store.setJSON('member/' + id, merged, condition);
    if (result.modified) return merged;
  }
  throw new Error('concurrent member update');
}

async function processJob(ctx, id) {
  const { store, env, log, now } = ctx;
  const key = 'signup/' + id;
  const current = await store.getWithMetadata(key, json);
  if (!current) return;
  const job = current.data;
  if (job.next > now()) return;
  if (job.expires <= now()) {
    if (job.phase === 'request') log('error', 'newsletter_confirmation_expired_unsent');
    if (job.phase === 'confirmed') log('error', 'newsletter_welcome_expired');
    const expired = await store.setJSON(
      key,
      { phase: 'expired', expires: 0 },
      { onlyIfMatch: current.etag },
    );
    if (expired.modified) {
      await store.delete(key);
      if (job.hash && (await store.get('pending/' + job.hash)) === id)
        await store.delete('pending/' + job.hash);
    }
    return;
  }
  if (job.phase === 'waiting') return;
  if (!['request', 'confirmed'].includes(job.phase)) return;
  if (!sendsAllowed(env)) return;
  const claimed = await store.setJSON(
    key,
    { ...job, next: now() + 90000, leased: true },
    { onlyIfMatch: current.etag },
  );
  if (!claimed.modified) return;
  const save = (data) => store.setJSON(key, data, { onlyIfMatch: claimed.etag });
  const finish = async () => {
    const result = await save({ phase: 'done', expires: 0 });
    if (result.modified) {
      await store.delete(key);
      if (job.hash && (await store.get('pending/' + job.hash)) === id)
        await store.delete('pending/' + job.hash);
    }
  };
  try {
    const email = open(env, id, job.encrypted);
    const hash = emailHash(env, email);
    const kitCtx = kit(ctx);
    if (await blocked(ctx, hash)) {
      const stoppedMember = await memberRecord(ctx, id);
      if (
        job.phase === 'confirmed' &&
        stoppedMember?.data?.kitId &&
        stoppedMember.data.tagged &&
        !stoppedMember.data.stopped
      ) {
        if (stoppedMember.data.created) await kitCtx.unsubscribe(stoppedMember.data.kitId);
        else await kitCtx.untag(stoppedMember.data.kitId);
        await saveMember(ctx, id, { stopped: true });
      }
      log('info', 'newsletter_suppressed');
      return await finish();
    }
    if (!allowedRecipient(env, email)) {
      log('info', 'newsletter_not_allowed');
      return await finish();
    }
    let row = await kitCtx.find(email);
    if (row && row.state !== 'active') {
      log(
        'info',
        row.state === 'inactive' ? 'newsletter_inactive_review' : 'newsletter_suppressed',
      );
      return await finish();
    }
    const existing = await memberRecord(ctx, id);
    if (!existing && row && (await kitCtx.listed(row))) {
      log('info', 'newsletter_signup_existing');
      return await finish();
    }
    if (job.phase === 'request') {
      const { message, key: idempotencyKey } = messageFor(ctx, 'confirm', id, email, job.locale);
      const deadline = now() + 8000;
      const result = await sendEmail(message, {
        ...ctx,
        deadline,
        apiKey: env.CHESS_NEWSLETTER_RESEND_API_KEY,
        idempotencyKey,
        onRetry: () => log('warn', 'newsletter_confirmation_retry'),
      });
      if (result.outcome === 'rejected') {
        log('error', 'newsletter_confirmation_rejected');
        return await finish();
      }
      if (!['sent', 'duplicate'].includes(result.outcome)) throw new Error('resend');
      const saved = await save({ ...job, kitId: row?.id, phase: 'waiting', next: job.expires });
      if (!saved.modified) throw new Error('lease');
      log('info', 'newsletter_confirmation_accepted');
      return;
    }
    // Confirmed: enroll (create only when absent, then tag) and send one welcome.
    const deadline = now() + 8000;
    let created = false;
    if (!row) {
      row = await kitCtx.create(email);
      created = true;
      if (row.state !== 'active') {
        log('info', 'newsletter_suppressed');
        return await finish();
      }
    }
    const onForm = existing?.data?.onForm ?? (await kitCtx.onForm(row));
    const member = await saveMember(ctx, id, {
      hash,
      kitId: row.id,
      created: existing?.data?.created ?? created,
      onForm,
      requested: job.created,
      consented: job.confirmed,
      source: 'epsilon-chess-newsletter-v1',
    });
    if ((await blocked(ctx, hash)) || member.stopped) {
      log('info', 'newsletter_suppressed');
      return await finish();
    }
    if (!member.tagged) {
      await kitCtx.tag(row.id);
      await saveMember(ctx, id, { tagged: true });
    }
    if ((await blocked(ctx, hash)) || (await memberRecord(ctx, id))?.data?.stopped) {
      log('info', 'newsletter_stop_race');
      if (member.created) await kitCtx.unsubscribe(row.id);
      else await kitCtx.untag(row.id);
      await saveMember(ctx, id, { stopped: true });
      return await finish();
    }
    const { message, key: idempotencyKey } = messageFor(ctx, 'welcome', id, email, job.locale);
    const result = await sendEmail(message, {
      ...ctx,
      deadline,
      apiKey: env.CHESS_NEWSLETTER_RESEND_API_KEY,
      idempotencyKey,
      onRetry: () => log('warn', 'newsletter_welcome_retry'),
    });
    if (result.outcome === 'rejected') {
      log('error', 'newsletter_welcome_rejected');
      await saveMember(ctx, id, { rejected: true });
      return await finish();
    }
    if (!['sent', 'duplicate'].includes(result.outcome)) throw new Error('resend');
    await saveMember(ctx, id, { welcomed: true });
    log('info', 'newsletter_welcome_accepted');
    await finish();
  } catch {
    const attempts = (job.attempts ?? 0) + 1;
    await save({
      ...job,
      attempts,
      next: Math.min(job.expires, now() + Math.min(hour, 60000 * 2 ** attempts)),
    });
    log('error', 'newsletter_retry_queued');
  }
}

async function processStop(ctx, id) {
  const { store, log, now } = ctx;
  const key = 'stop/' + id;
  const task = await store.getWithMetadata(key, json);
  if (!task) return;
  if (task.data.status === 'done') {
    await store.delete(key);
    return;
  }
  const member = await memberRecord(ctx, id);
  const kitId = task.data.kitId ?? member?.data?.kitId;
  if (!kitId) {
    await store.setJSON(key, { ...task.data, status: 'done' }, { onlyIfMatch: task.etag });
    await store.delete(key);
    return;
  }
  const kitCtx = kit(ctx);
  const created = Boolean(task.data.created ?? member?.data?.created);
  if (created) await kitCtx.unsubscribe(kitId);
  else await kitCtx.untag(kitId);
  if (member) await saveMember(ctx, id, { stopped: true, stopAt: now() });
  if (member?.data?.onForm && !created) log('warn', 'newsletter_stop_review');
  log('info', 'newsletter_stopped');
  const done = await store.setJSON(
    key,
    { ...task.data, status: 'done' },
    { onlyIfMatch: task.etag },
  );
  if (done.modified) await store.delete(key);
}

async function admit({ store, env, now, ip }, email) {
  const address = mac(env, 'email/' + email).toString('hex');
  const client = mac(env, 'ip/' + ip).toString('hex');
  for (let i = 0; i < 4; i++) {
    const old = await store.getWithMetadata('window', json);
    const at = now();
    const recent = (old?.data ?? []).filter((x) => at - x.at < hour);
    const same = recent.filter((x) => x.address === address);
    if (same.some((x) => at - x.at < 600000) || same.length >= 3) return 'duplicate';
    if (recent.length >= 100 || recent.filter((x) => x.client === client).length >= 10)
      return 'limited';
    recent.push({ at, client, address });
    const result = await store.setJSON(
      'window',
      recent,
      old ? { onlyIfMatch: old.etag } : { onlyIfNew: true },
    );
    if (result.modified) return 'ok';
  }
  return 'limited';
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

function validOriginAndType(request) {
  return (
    request.headers.get('origin') === origin &&
    request.headers.get('content-type')?.split(';')[0] === 'application/x-www-form-urlencoded'
  );
}

async function readFields(request) {
  if (Number(request.headers.get('content-length')) > 1024) return null;
  const body = await request.text();
  if (body.length > 1024) return null;
  return new URLSearchParams(body);
}

async function handleSignup(request, ctx) {
  const { store, env, now } = ctx;
  const current = mode(env);
  if (!baseConfigured(env) || !['public', 'controlled'].includes(current)) {
    return say(503, 'signupUnavailable', requestLocale(request));
  }
  if (request.method !== 'POST' || !validOriginAndType(request)) return reply(403);
  const fields = await readFields(request);
  if (!fields) return reply(413);
  const locale = requestLocale(request, fields);
  const inbox = () => redirect('/newsletter/check-email/', locale);
  if (fields.get('website')) return inbox();
  const email = (fields.get('email_address') ?? '').trim().toLowerCase();
  if (email.length > 254 || !EMAIL.test(email)) return say(400, 'invalidEmail', locale);
  if (current === 'controlled' && !allowedRecipient(env, email)) return inbox();
  const hash = emailHash(env, email);
  if ((await store.get('blocked/' + hash)) !== null) return inbox();
  const pendingKey = 'pending/' + hash;
  const pending = await store.get(pendingKey);
  if (pending) {
    const existing = await store.getWithMetadata('signup/' + pending, json);
    if (existing && existing.data.expires > now()) return inbox();
    await store.delete(pendingKey);
  }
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
    hash,
    locale,
  };
  await store.setJSON('signup/' + id, job, { onlyIfNew: true });
  if (!(await store.setJSON(pendingKey, id, { onlyIfNew: true })).modified) {
    await store.delete('signup/' + id);
    return inbox();
  }
  await processJob(ctx, id);
  return inbox();
}

async function handleConfirm(request, ctx) {
  const { store, env, now } = ctx;
  if (!sendsAllowed(env)) return say(503, 'signupUnavailable', requestLocale(request));
  if (request.method !== 'POST' || !validOriginAndType(request)) return reply(403);
  const fields = await readFields(request);
  if (!fields) return reply(413);
  const locale = requestLocale(request, fields);
  const confirmed = () => redirect('/newsletter/confirmed/', locale);
  const invalid = () =>
    say(400, 'invalidLink', locale, {
      url: 'epsilonchess.org' + localizePath('/newsletter/', locale),
    });
  const id = verifyToken(env, fields.get('token') ?? '', 'confirm');
  if (!id || fields.get('consent') !== 'yes') return invalid();
  const key = 'signup/' + id;
  const record = await store.getWithMetadata(key, json);
  const at = now();
  if (record) {
    if (!['request', 'waiting'].includes(record.data.phase) || record.data.expires <= at) {
      const member = await memberRecord(ctx, id);
      if (record.data.phase === 'confirmed' || member) return confirmed();
      return invalid();
    }
    const job = {
      ...record.data,
      phase: 'confirmed',
      confirmed: at,
      next: at,
      expires: at + 24 * hour,
      attempts: 0,
      // The welcome email follows the page the reader confirmed on.
      locale: matchLocale(fields.get('locale')) ?? record.data.locale,
    };
    if (!(await store.setJSON(key, job, { onlyIfMatch: record.etag })).modified) {
      const latest = await store.getWithMetadata(key, json);
      if (latest?.data?.phase === 'confirmed' || (await memberRecord(ctx, id))) return confirmed();
      return invalid();
    }
    await processJob(ctx, id);
    return confirmed();
  }
  if (await memberRecord(ctx, id)) return confirmed();
  return invalid();
}

async function handleStop(request, ctx) {
  const { store, env, now } = ctx;
  if (!stopConfigured(env)) return say(503, 'stopUnavailable', requestLocale(request));
  if (request.method !== 'POST') return reply(405);
  const url = new URL(request.url);
  let id;
  let fields = null;
  if (validOriginAndType(request)) {
    fields = await readFields(request);
    if (!fields) return reply(413);
    id = verifyToken(env, fields.get('token') ?? '', 'stop');
  } else if (
    request.headers.get('content-type')?.split(';')[0] === 'application/x-www-form-urlencoded'
  ) {
    fields = await readFields(request);
    if (!fields) return reply(413);
    if (fields.get('List-Unsubscribe') === 'One-Click') {
      id = verifyToken(env, url.searchParams.get('token') ?? '', 'stop');
    }
  }
  if (!id) return say(400, 'invalidStopLink', requestLocale(request, fields));
  const job = await store.getWithMetadata('signup/' + id, json);
  const member = await memberRecord(ctx, id);
  let hash = member?.data?.hash;
  if (!hash && job) hash = emailHash(env, open(env, id, job.data.encrypted));
  if (!hash) return say(400, 'invalidStopLink', requestLocale(request, fields));
  await store.setJSON('blocked/' + hash, { at: now() }, { onlyIfNew: true });
  const existingStop = await store.getWithMetadata('stop/' + id, json);
  if (!existingStop) {
    await store.setJSON(
      'stop/' + id,
      {
        kitId: member?.data?.kitId ?? job?.data?.kitId ?? null,
        created: Boolean(member?.data?.created),
        at: now(),
        status: 'pending',
      },
      { onlyIfNew: true },
    );
  }
  if (job) {
    await store.delete('signup/' + id);
    if (job.data.hash && (await store.get('pending/' + job.data.hash)) === id)
      await store.delete('pending/' + job.data.hash);
  }
  try {
    await processStop(ctx, id);
  } catch {
    ctx.log('warn', 'newsletter_stop_retry');
  }
  if (fields?.get('List-Unsubscribe') === 'One-Click') return reply(200, 'Unsubscribed');
  return redirect('/newsletter/unsubscribed/', requestLocale(request, fields));
}

export async function handleNewsletter(request, ctx) {
  // Legacy unversioned routes stay as aliases for existing clients and sent emails.
  const path = new URL(request.url).pathname.replace(/^\/api\/v1(?=\/)/, '/api');
  const { env } = ctx;
  if (path === '/api/newsletter-stop') return handleStop(request, ctx);
  if (!sendsAllowed(env)) return say(503, 'signupUnavailable', requestLocale(request));
  if (path === '/api/newsletter-confirm') return handleConfirm(request, ctx);
  if (path === '/api/newsletter-signup') return handleSignup(request, ctx);
  return reply(404);
}

export async function drain(ctx) {
  const { store, env, now } = ctx;
  const until = now() + 10000;
  if (stopConfigured(env)) {
    const stops = (await store.list({ prefix: 'stop/' })).blobs.map((x) => x.key).sort();
    for (const key of stops) {
      if (now() >= until) return;
      try {
        await processStop(ctx, key.slice('stop/'.length));
      } catch {
        ctx.log('warn', 'newsletter_stop_retry');
      }
    }
  }
  if (!sendsAllowed(env)) return;
  const window = await store.getWithMetadata('window', json);
  if (window?.data.length && window.data.every((x) => now() - x.at >= hour)) {
    await store.setJSON('window', [], { onlyIfMatch: window.etag });
  }
  const keys = (await store.list({ prefix: 'signup/' })).blobs.map((x) => x.key).sort();
  const cursor = await store.get('cursor');
  const index = keys.findIndex((key) => key > (cursor ?? ''));
  let last;
  for (const key of keys.slice(Math.max(index, 0))) {
    if (now() >= until) break;
    await processJob(ctx, key.slice('signup/'.length));
    last = key;
  }
  if (last) await store.set('cursor', last);
}
