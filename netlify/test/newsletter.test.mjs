// Offline only. Storage, clock, Kit and Resend are in memory.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { handleNewsletter, drain, publicOpen, stopConfigured } from '../lib/newsletter.mjs';

const origin = 'https://epsilonchess.org';
const ada = 'ada@example.invalid';
const bob = 'bob@example.invalid';
const hour = 3600000;

function setup(overrides = {}) {
  let time = Date.UTC(2027, 0, 5, 12),
    version = 0,
    nextId = 100;
  const env = {
    CHESS_NEWSLETTER_MODE: 'public',
    CHESS_NEWSLETTER_SIGNUP_SECRET: randomBytes(32).toString('base64url'),
    CHESS_NEWSLETTER_TAG_ID: '9001',
    CHESS_NEWSLETTER_KIT_API_KEY: 'mock-kit',
    CHESS_NEWSLETTER_RESEND_API_KEY: 'mock-resend',
    ...overrides,
  };
  const data = new Map(),
    people = new Map(),
    accepted = new Map(),
    calls = [],
    writes = [],
    logs = [];
  const c = {
    env,
    data,
    people,
    accepted,
    calls,
    writes,
    logs,
    ip: '192.0.2.1',
    fail: null,
    loseReply: null,
    now: () => time,
    advance(ms) {
      time += ms;
    },
    person(email, state, extra = {}) {
      const row = {
        id: nextId++,
        email_address: email,
        state,
        created_at: new Date(time).toISOString(),
        tags: [],
        forms: [],
        ...extra,
      };
      people.set(email, row);
      return row;
    },
  };
  const byId = (id) => [...people.values()].find((row) => String(row.id) === String(id));
  const store = {
    get: async (key) => data.get(key)?.data ?? null,
    set: async (key, value) => {
      data.set(key, { data: value, etag: String(++version) });
    },
    delete: async (key) => {
      data.delete(key);
    },
    list: async ({ prefix }) => ({
      blobs: [...data.keys()].filter((key) => key.startsWith(prefix)).map((key) => ({ key })),
    }),
    getWithMetadata: async (key) => (data.has(key) ? structuredClone(data.get(key)) : null),
    async setJSON(key, value, options = {}) {
      const row = data.get(key);
      if (row ? row.etag !== options.onlyIfMatch : !options.onlyIfNew) return { modified: false };
      const etag = String(++version);
      data.set(key, { data: structuredClone(value), etag });
      return { modified: true, etag };
    },
  };
  c.store = store;

  function kitAnswer(url, method, body) {
    const path = url.pathname.replace(/^\/v4/, '');
    const page = (rows, field = 'subscribers') =>
      Response.json({ [field]: rows, pagination: { has_next_page: false } });
    if (path === '/subscribers' && method === 'GET') {
      assert.equal(url.searchParams.get('status'), 'all');
      const row = people.get(url.searchParams.get('email_address'));
      return page(row ? [structuredClone(row)] : []);
    }
    if (path === '/subscribers' && method === 'POST') {
      const existing = people.get(body.email_address);
      if (existing)
        return Response.json({ subscriber: structuredClone(existing) }, { status: 200 });
      const row = c.person(body.email_address, body.state);
      return Response.json({ subscriber: structuredClone(row) }, { status: 201 });
    }
    const tags = /^\/subscribers\/(\d+)\/tags$/.exec(path);
    if (tags && method === 'GET') {
      const row = byId(tags[1]);
      if (!row) return Response.json({}, { status: 404 });
      return page(
        row.tags.map((id) => ({ id })),
        'tags',
      );
    }
    const tag = /^\/tags\/(\d+)\/subscribers\/(\d+)$/.exec(path);
    if (tag) {
      const row = byId(tag[2]);
      if (!row) return Response.json({}, { status: 404 });
      const id = Number(tag[1]);
      if (method === 'POST') {
        if (!row.tags.includes(id)) row.tags.push(id);
        return Response.json({ subscriber: structuredClone(row) });
      }
      if (method === 'DELETE') {
        row.tags = row.tags.filter((value) => value !== id);
        return new Response(null, { status: 204 });
      }
    }
    if (/^\/forms\/10360724\/subscribers$/.test(path) && method === 'GET') {
      const after = url.searchParams.get('created_after');
      const before = url.searchParams.get('created_before');
      const rows = [...people.values()].filter(
        (row) =>
          row.forms.includes(10360724) &&
          row.created_at.slice(0, 10) >= after &&
          row.created_at.slice(0, 10) <= before,
      );
      return page(
        rows.map((row) => ({ id: row.id, email_address: row.email_address, state: row.state })),
      );
    }
    const single = /^\/subscribers\/(\d+)$/.exec(path);
    if (single && method === 'GET') {
      const row = byId(single[1]);
      return row
        ? Response.json({ subscriber: structuredClone(row) })
        : Response.json({}, { status: 404 });
    }
    const stop = /^\/subscribers\/(\d+)\/unsubscribe$/.exec(path);
    if (stop && method === 'POST') {
      const row = byId(stop[1]);
      if (!row) return Response.json({}, { status: 404 });
      row.state = 'inactive';
      return Response.json({ subscriber: structuredClone(row) });
    }
    throw new Error('unexpected Kit call ' + method + ' ' + path);
  }

  c.fetch = async (url, init = {}) => {
    const method = init.method ?? 'GET';
    const target = new URL(String(url));
    calls.push(method + ' ' + target.hostname + target.pathname);
    if (c.fail) {
      const failure = c.fail(method, target, init);
      if (failure) return failure;
    }
    if (target.hostname === 'api.resend.com') {
      assert.equal(init.headers.authorization, 'Bearer mock-resend');
      const key = init.headers['idempotency-key'];
      const body = JSON.parse(init.body);
      const sealed = JSON.stringify(body);
      if (accepted.has(key) && accepted.get(key).sealed !== sealed) {
        return Response.json({ name: 'invalid_idempotent_request' }, { status: 409 });
      }
      if (!accepted.has(key)) accepted.set(key, { key, sealed, body });
      if (c.loseReply?.(method, target)) throw new Error('lost reply');
      return Response.json({ id: 'email_' + accepted.size });
    }
    assert.equal(target.hostname, 'api.kit.com');
    assert.equal(init.headers['X-Kit-Api-Key'], 'mock-kit');
    assert.equal(init.redirect, 'error');
    if (method !== 'GET') writes.push(method + ' ' + target.pathname);
    const response = kitAnswer(target, method, init.body ? JSON.parse(init.body) : undefined);
    if (c.loseReply?.(method, target)) throw new Error('lost reply');
    return response;
  };
  c.ctx = {
    env,
    store,
    ip: c.ip,
    now: c.now,
    fetch: c.fetch,
    sleep: async (ms) => {
      time += ms;
    },
    log: (level, name, fields) => logs.push({ level, name, ...fields }),
  };
  c.request = async (path, fields = {}, opts = {}) => {
    const method = opts.method ?? 'POST';
    const headers = opts.headers ?? {
      origin: opts.from === undefined ? origin : opts.from,
      'content-type': opts.type ?? 'application/x-www-form-urlencoded',
    };
    const clean = Object.fromEntries(Object.entries(headers).filter(([, value]) => value !== null));
    const body = ['GET', 'HEAD'].includes(method)
      ? undefined
      : (opts.raw ?? new URLSearchParams(fields).toString());
    return handleNewsletter(
      new Request((opts.site ?? origin) + path, { method, headers: clean, body }),
      c.ctx,
    );
  };
  c.signup = (email, opts) =>
    c.request('/api/v1/newsletter-signup', { email_address: email }, opts);
  c.confirm = (token, opts) =>
    c.request('/api/v1/newsletter-confirm', { token, consent: 'yes' }, opts);
  c.stop = (token, opts) => c.request('/api/v1/newsletter-stop', { token }, opts);
  c.drain = async (ms = 0) => {
    time += ms;
    await drain(c.ctx);
  };
  c.mail = (email, kind) =>
    [...accepted.values()].filter(
      (item) => item.body.to?.[0] === email && (!kind || item.key.endsWith('/' + kind)),
    );
  c.counts = (email) => [c.mail(email, 'confirm').length, c.mail(email, 'welcome').length];
  c.confirmToken = (email) =>
    c
      .mail(email, 'confirm')
      .at(-1)
      .body.text.match(/newsletter\/confirm\/#([\w.-]+)/)[1];
  c.stopToken = (email, kind = 'welcome') =>
    c
      .mail(email, kind)
      .at(-1)
      .body.text.match(/newsletter\/unsubscribe\/#([\w.-]+)/)[1];
  return c;
}

test('off by default, incomplete configuration and previews never send', async () => {
  for (const change of [
    { CHESS_NEWSLETTER_MODE: undefined },
    { CHESS_NEWSLETTER_MODE: 'off' },
    { CHESS_NEWSLETTER_MODE: 'on' },
    { CHESS_NEWSLETTER_MODE: 'PUBLIC' },
    { CHESS_NEWSLETTER_KIT_API_KEY: '' },
    { CHESS_NEWSLETTER_RESEND_API_KEY: '' },
    { CHESS_NEWSLETTER_TAG_ID: '' },
    { CHESS_NEWSLETTER_TAG_ID: 'abc' },
    { CHESS_NEWSLETTER_SIGNUP_SECRET: 'short' },
    { CHESS_NEWSLETTER_REPLY_TO: 'not-an-address' },
  ]) {
    const c = setup(change);
    assert.equal((await c.signup(ada)).status, 503);
    await c.drain(hour);
    assert.equal(c.calls.length + c.data.size, 0);
    assert.equal(publicOpen(c.env), false);
    assert.equal(
      stopConfigured(c.env),
      /^[A-Za-z0-9_-]{43}$/.test(c.env.CHESS_NEWSLETTER_SIGNUP_SECRET ?? '') &&
        Boolean(c.env.CHESS_NEWSLETTER_KIT_API_KEY),
    );
  }
  const publicEnv = setup().env;
  assert.equal(publicOpen(publicEnv), true);
  assert.equal(publicOpen({ ...publicEnv, CHESS_NEWSLETTER_MODE: 'drain' }), false);
  const { default: signupFunction } = await import('../functions/newsletter-signup.mjs');
  const { default: retriesFunction } = await import('../functions/newsletter-retries.mjs');
  for (const deploy of [
    undefined,
    { context: 'deploy-preview', published: true },
    { context: 'production', published: false },
  ]) {
    assert.equal((await signupFunction(null, { deploy })).status, 503);
    await retriesFunction(null, { deploy });
  }
});

test('one confirmation, deliberate same-origin confirmation, one tag and one welcome', async () => {
  const c = setup();
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal(c.writes.length, 0, 'no Kit write before consent');
  const proof = c.confirmToken(ada);
  const before = JSON.stringify([...c.data]);
  for (const method of ['GET', 'HEAD', 'OPTIONS']) {
    await c.request('/api/v1/newsletter-confirm', { token: proof, consent: 'yes' }, { method });
    await c.request('/api/v1/newsletter-signup', { email_address: ada }, { method });
  }
  assert.equal(JSON.stringify([...c.data]), before);
  assert.equal((await c.confirm(proof, { from: 'https://evil.example' })).status, 403);
  assert.equal((await c.confirm(proof, { from: 'null' })).status, 403);
  assert.equal((await c.confirm(proof, { type: 'application/json' })).status, 403);
  assert.equal(
    (await c.request('/api/v1/newsletter-confirm', { token: proof, consent: 'no' })).status,
    400,
  );
  const flipped = proof.slice(0, -1) + (proof.endsWith('A') ? 'B' : 'A');
  assert.equal((await c.confirm(flipped)).status, 400);
  assert.equal(c.writes.length, 0);
  assert.equal((await c.confirm(proof)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 1]);
  const row = c.people.get(ada);
  assert.equal(row.state, 'active');
  assert.deepEqual(row.tags, [9001]);
  assert.ok(c.writes.every((write) => !write.includes('/forms/')));
  for (const message of c.mail(ada)) {
    assert.equal(message.body.from, 'Epsilon Chess <chess@madebyepsilon.com>');
    assert.equal(message.body.reply_to, 'nate@epsilonchess.org');
    assert.equal(message.body.headers['List-Unsubscribe-Post'], 'List-Unsubscribe=One-Click');
    assert.ok(message.body.headers['List-Unsubscribe'].includes('/api/v1/newsletter-stop?token='));
    assert.doesNotMatch(message.body.html, /<img|<script|undefined/);
  }
});

test('configurable reply-to is used and malformed values fail closed', async () => {
  const c = setup({ CHESS_NEWSLETTER_REPLY_TO: 'hello@epsilonchess.org' });
  await c.signup(ada);
  assert.equal(c.mail(ada, 'confirm')[0].body.reply_to, 'hello@epsilonchess.org');
  await c.confirm(c.confirmToken(ada));
  assert.equal(c.mail(ada, 'welcome')[0].body.reply_to, 'hello@epsilonchess.org');
});

test('duplicate, concurrent and replayed signups send nothing more', async () => {
  const c = setup();
  await Promise.all([
    c.signup(ada),
    c.signup(ada.toUpperCase()),
    c.signup(' ADA@example.invalid '),
    c.signup(ada),
  ]);
  assert.deepEqual(c.counts(ada), [1, 0]);
  const proof = c.confirmToken(ada);
  const results = await Promise.all([c.confirm(proof), c.confirm(proof), c.confirm(proof)]);
  assert.ok(results.every((response) => response.status === 303 || response.status === 400));
  assert.equal((await c.confirm(proof)).status, 303);
  await c.drain(hour);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(c.writes.filter((write) => write === 'POST /v4/subscribers').length, 1);
  c.advance(2 * hour);
  assert.equal((await c.signup(ada)).status, 303);
  await c.drain(hour);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(
    c.writes.filter((write) => write === 'POST /v4/tags/9001/subscribers/100').length,
    1,
  );
});

test('link expiry, fresh signup and pending index', async () => {
  const c = setup();
  await c.signup(ada);
  const old = c.confirmToken(ada);
  c.advance(11 * 60 * 1000);
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0], 'pending link blocks a second confirmation');
  c.advance(12 * hour);
  assert.equal((await c.confirm(old)).status, 400);
  await c.drain();
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [2, 0]);
  assert.equal((await c.confirm(old)).status, 400);
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [2, 1]);
});

test('existing form or tag subscribers get no duplicate mail; other lists may join', async () => {
  for (const extra of [{ forms: [10360724] }, { tags: [9001] }]) {
    const c = setup();
    c.person(ada, 'active', extra);
    assert.equal((await c.signup(ada)).status, 303);
    assert.deepEqual(c.counts(ada), [0, 0]);
    assert.equal(c.writes.length, 0);
    assert.ok(c.logs.some((entry) => entry.name === 'newsletter_signup_existing'));
  }
  const c = setup();
  const row = c.person(ada, 'active', { tags: [77], forms: [55] });
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(row.state, 'active');
  assert.deepEqual(row.tags, [77, 9001]);
});

test('suppressed states are never mailed, changed or reactivated', async () => {
  for (const state of ['inactive', 'cancelled', 'bounced', 'complained', 'something-new']) {
    const c = setup();
    const row = c.person(ada, state);
    assert.equal((await c.signup(ada)).status, 303);
    await c.drain(hour);
    assert.deepEqual(c.counts(ada), [0, 0]);
    assert.equal(c.writes.length, 0);
    assert.equal(row.state, state);
  }
});

test('suppression after confirmation blocks enrollment and welcome', async () => {
  const c = setup();
  await c.signup(ada);
  c.person(ada, 'cancelled');
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal(c.writes.length, 0);
});

test('rate limits deny excess requests per IP and per address', async () => {
  const c = setup();
  for (let i = 0; i < 10; i++) {
    assert.equal((await c.signup(`user${i}@example.invalid`)).status, 303);
  }
  assert.equal((await c.signup('eleventh@example.invalid')).status, 429);
  assert.equal(await storeCount(c, 'signup/'), 10);

  const d = setup();
  await d.signup(ada);
  await d.confirm(d.confirmToken(ada));
  assert.deepEqual(d.counts(ada), [1, 1]);
  for (let i = 0; i < 2; i++) {
    d.advance(11 * 60 * 1000);
    assert.equal((await d.signup(ada)).status, 303);
    await d.drain(hour);
    assert.deepEqual(d.counts(ada), [1, 1]);
  }
  d.advance(11 * 60 * 1000);
  assert.equal((await d.signup(ada)).status, 303);
  assert.deepEqual(d.counts(ada), [1, 1], 'fourth attempt in an hour is ignored');
});
async function storeCount(c, prefix) {
  return (await c.store.list({ prefix })).blobs.length;
}

test('transient failures retry with the same idempotency key and recover', async () => {
  const c = setup();
  c.fail = (method, url) =>
    url.hostname === 'api.resend.com'
      ? Response.json({ name: 'temporary' }, { status: 503 })
      : null;
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [0, 0]);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_retry_queued'));
  c.fail = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 0]);
  const keys = [...c.accepted.values()].map((item) => item.key);
  assert.equal(keys.length, 1);

  // Lose the welcome reply after Resend accepted it; the retry reuses the same key.
  c.fail = (method, url) => {
    if (url.hostname !== 'api.resend.com') return null;
    const key = c.mail(ada, 'welcome').length ? 'seen' : null;
    if (!key) return new Response('lost', { status: 500 });
    return null;
  };
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  c.fail = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(c.writes.filter((write) => write === 'POST /v4/subscribers').length, 1);
  assert.equal(
    c.writes.filter((write) => write === 'POST /v4/tags/9001/subscribers/100').length,
    1,
  );
});

test('uncertain acceptance reuses the same idempotency key and never duplicates', async () => {
  const c = setup();
  c.loseReply = (method, url) => url.hostname === 'api.resend.com';
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal(c.accepted.size, 1, 'Resend accepted the confirmation once despite lost replies');
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_retry_queued'));
  c.loseReply = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal(c.accepted.size, 1);

  // Accept the welcome, lose every reply, then recover by reusing the same key.
  c.loseReply = (method, url) =>
    url.hostname === 'api.resend.com' && c.mail(ada, 'welcome').length > 0;
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(c.accepted.size, 2);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_retry_queued'));
  c.loseReply = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.equal(c.accepted.size, 2);
  assert.equal(c.writes.filter((write) => write === 'POST /v4/subscribers').length, 1);
  assert.equal(
    c.writes.filter((write) => write === 'POST /v4/tags/9001/subscribers/100').length,
    1,
  );
});

test('a sender change between attempts sends nothing twice and keeps emailed links working', async () => {
  const c = setup();
  // Resend accepted each message from the old address, but the reply was lost before the release.
  const acceptedFromOldSender = (kind) => {
    const item = c.mail(ada, kind)[0];
    item.body.from = 'Epsilon Chess <newsletter@mail.epsilonchess.org>';
    item.sealed = JSON.stringify(item.body);
  };
  c.loseReply = (method, url) => url.hostname === 'api.resend.com';
  await c.signup(ada);
  acceptedFromOldSender('confirm');
  c.loseReply = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_confirmation_accepted'));

  c.loseReply = (method, url) => url.hostname === 'api.resend.com';
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  acceptedFromOldSender('welcome');
  c.loseReply = null;
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 1]);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_welcome_accepted'));
  assert.equal((await c.stop(c.stopToken(ada))).status, 303);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_stopped'));
});

test('opt-out blocks future signups, removes the dedicated tag and keeps other lists', async () => {
  const c = setup();
  const row = c.person(ada, 'active', { tags: [77], forms: [55] });
  await c.signup(ada);
  const stopProof = c.stopToken(ada, 'confirm');
  assert.equal(
    (await c.request('/api/v1/newsletter-stop', { token: stopProof }, { method: 'GET' })).status,
    405,
  );
  assert.equal(
    (
      await c.request(
        '/api/v1/newsletter-stop',
        { token: stopProof },
        { from: 'https://evil.example' },
      )
    ).status,
    400,
  );
  assert.equal((await c.stop(stopProof)).status, 303);
  assert.deepEqual(row.tags, [77]);
  assert.equal(row.state, 'active', 'other Kit lists stay intact');
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 400);
  c.advance(2 * hour);
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.ok(c.logs.some((entry) => entry.name === 'newsletter_stopped'));

  // Stop retries until Kit accepts, and works when public mode is off.
  const d = setup();
  await d.signup(ada);
  await d.confirm(d.confirmToken(ada));
  const proof = d.stopToken(ada);
  d.env.CHESS_NEWSLETTER_MODE = 'off';
  d.fail = (method, url) =>
    url.hostname === 'api.kit.com' ? new Response(null, { status: 503 }) : null;
  assert.equal((await d.stop(proof)).status, 303);
  assert.ok(d.logs.some((entry) => entry.name === 'newsletter_stop_retry'));
  assert.equal(d.people.get(ada).state, 'active');
  d.fail = null;
  await d.drain();
  assert.equal(d.people.get(ada).state, 'inactive', 'flow-created subscribers are unsubscribed');
});

test('one-click unsubscribe POST works without Origin and does not reactivate', async () => {
  const c = setup();
  await c.signup(ada);
  await c.confirm(c.confirmToken(ada));
  const token = c.stopToken(ada);
  const target = origin + '/api/v1/newsletter-stop?token=' + token;
  const response = await handleNewsletter(
    new Request(target, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: 'List-Unsubscribe=One-Click',
    }),
    c.ctx,
  );
  assert.equal(response.status, 200);
  assert.equal(c.people.get(ada).state, 'inactive');
});

test('drain finishes queued confirmations while off pauses them', async () => {
  const c = setup();
  c.fail = (method, url) =>
    url.hostname === 'api.resend.com' ? new Response(null, { status: 503 }) : null;
  await c.signup(ada);
  assert.deepEqual(c.counts(ada), [0, 0]);
  c.fail = null;
  c.env.CHESS_NEWSLETTER_MODE = 'off';
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [0, 0]);
  c.env.CHESS_NEWSLETTER_MODE = 'drain';
  await c.drain(5 * 60 * 1000);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal((await c.signup(bob)).status, 503);
});

test('controlled mode only accepts the test inbox and keeps the site closed', async () => {
  const c = setup({
    CHESS_NEWSLETTER_MODE: 'controlled',
    CHESS_NEWSLETTER_TEST_ADDRESS: ada,
  });
  assert.equal(publicOpen(c.env), false);
  assert.equal((await c.signup(bob)).status, 303);
  assert.deepEqual(c.counts(bob), [0, 0]);
  assert.equal(c.calls.length, 0);
  assert.equal((await c.signup(ada)).status, 303);
  assert.deepEqual(c.counts(ada), [1, 0]);
  assert.equal((await c.confirm(c.confirmToken(ada))).status, 303);
  assert.deepEqual(c.counts(ada), [1, 1]);
});

test('legacy unversioned newsletter routes remain compatible aliases', async () => {
  const c = setup();
  assert.equal((await c.request('/api/newsletter-signup', { email_address: ada })).status, 303);
  const confirmation = c.mail(ada, 'confirm')[0].body;
  assert.ok(
    confirmation.headers['List-Unsubscribe'].startsWith(
      '<' + origin + '/api/v1/newsletter-stop?token=',
    ),
    'new email links use the canonical route',
  );
  assert.equal(
    (await c.request('/api/newsletter-confirm', { token: c.confirmToken(ada), consent: 'yes' }))
      .status,
    303,
  );
  assert.equal((await c.request('/api/newsletter-stop', { token: c.stopToken(ada) })).status, 303);
});

test('legacy one-click unsubscribe links keep working', async () => {
  const c = setup();
  await c.signup(ada);
  await c.confirm(c.confirmToken(ada));
  const token = c.stopToken(ada);
  const response = await handleNewsletter(
    new Request(origin + '/api/newsletter-stop?token=' + token, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: 'List-Unsubscribe=One-Click',
    }),
    c.ctx,
  );
  assert.equal(response.status, 200);
  assert.equal(c.people.get(ada).state, 'inactive');
});

test('newsletter flow stays in the visitor’s language, with English for older jobs', async () => {
  const c = setup();
  const post = (path, fields, headers = {}) =>
    c.request(path, fields, {
      headers: { origin, 'content-type': 'application/x-www-form-urlencoded', ...headers },
    });
  const signup = await post(
    '/api/v1/newsletter-signup',
    { locale: 'nl', email_address: ada },
    { cookie: 'eps_lang=de' },
  );
  assert.equal(signup.headers.get('location'), origin + '/nl/newsletter/check-email/');
  const confirmation = c.mail(ada, 'confirm')[0].body;
  assert.equal(
    confirmation.subject,
    'Bevestig je inschrijving voor de nieuwsbrief van Epsilon Chess',
  );
  assert.ok(confirmation.text.includes(origin + '/nl/newsletter/confirm/#'));
  assert.ok(confirmation.text.includes(origin + '/nl/newsletter/unsubscribe/#'));
  assert.ok(
    confirmation.headers['List-Unsubscribe'].startsWith(
      '<' + origin + '/api/v1/newsletter-stop?token=',
    ),
    'API paths have no locale',
  );
  const confirmed = await post('/api/v1/newsletter-confirm', {
    locale: 'de',
    token: c.confirmToken(ada),
    consent: 'yes',
  });
  assert.equal(confirmed.headers.get('location'), origin + '/de/newsletter/confirmed/');
  assert.equal(
    c.mail(ada, 'welcome')[0].body.subject,
    'Willkommen beim Newsletter von Epsilon Chess',
  );
  const stopped = await post('/api/v1/newsletter-stop', { locale: 'de', token: c.stopToken(ada) });
  assert.equal(stopped.headers.get('location'), origin + '/de/newsletter/unsubscribed/');
  const invalid = await post('/api/v1/newsletter-confirm', {
    locale: 'nl',
    token: 'x',
    consent: 'yes',
  });
  assert.equal(invalid.status, 400);
  assert.match(
    await invalid.text(),
    /^Deze link is ongeldig.* epsilonchess\.org\/nl\/newsletter\/\.$/,
  );

  // A request without the form field uses the browser. A job saved before this release has no language.
  const cookie = await post(
    '/api/v1/newsletter-signup',
    { email_address: bob },
    { 'accept-language': 'de' },
  );
  assert.equal(cookie.headers.get('location'), origin + '/de/newsletter/check-email/');
  const [key, record] = [...c.data].find(([name]) => name.startsWith('signup/'));
  delete record.data.locale;
  c.data.set(key, record);
  assert.equal((await c.confirm(c.confirmToken(bob))).status, 303);
  assert.equal(c.mail(bob, 'welcome')[0].body.subject, 'Welcome to the Epsilon Chess newsletter');
});
