import assert from 'node:assert/strict';
import { createHmac, randomUUID } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { after, before, beforeEach, test } from 'node:test';
import { getStore } from '@netlify/blobs';
import { BlobsServer } from '@netlify/blobs/server';
import { BOOK_FORM_ID, handleKitWebhook } from '../lib/book-delivery.mjs';

const SECRET = 'whsec_test';
const URL_WITH_KEY = `https://epsilonchess.org/book/#${'k'.repeat(43)}`;
const ENV = {
  KIT_WEBHOOK_SECRET: SECRET,
  NEWSLETTER_RESEND_API_KEY: 're_test',
  BOOK_DELIVERY_URL: URL_WITH_KEY,
};
const EMAIL = 'ada@example.com';
const NOW = Date.parse('2026-12-22T12:00:00Z');

// The real Blobs client against Netlify's local server. Netlify's conditional writes are atomic, but the
// local server checks and then writes in separate steps, so writes are queued to match production.
let queue = Promise.resolve();
const queuedWrites = (url, init) => {
  if (init?.method?.toLowerCase() !== 'put') return fetch(url, init);
  // The emulator caches ETags by file size and mtime. Separate local PUTs so
  // same-sized replacements never share a coarse filesystem timestamp.
  const result = queue.then(async () => {
    await new Promise((resolve) => setTimeout(resolve, 10));
    return fetch(url, init);
  });
  queue = result.catch(() => {});
  return result;
};
let directory, server, edgeURL, store, clock, logs, sends;
before(async () => {
  directory = await mkdtemp(path.join(tmpdir(), 'book-delivery-'));
  server = new BlobsServer({ directory, token: 'test' });
  edgeURL = `http://localhost:${(await server.start()).port}`;
});
after(async () => {
  await server.stop();
  await rm(directory, { recursive: true, force: true });
});
beforeEach(() => {
  store = getStore({
    name: `t-${randomUUID()}`,
    siteID: 'site',
    token: 'test',
    edgeURL,
    uncachedEdgeURL: edgeURL,
    consistency: 'strong',
    fetch: queuedWrites,
  });
  clock = NOW;
  logs = [];
  sends = [];
});

const ok = () => Response.json({ id: 'email_1' });
const fail = (status, name, headers) => () =>
  Response.json({ name, message: `about ${EMAIL}` }, { status, headers });

// Answers each send with the next response, repeating the last one.
function resend(...responses) {
  return async (url, init) => {
    sends.push({ url, headers: init.headers, body: JSON.parse(init.body) });
    return responses[Math.min(sends.length, responses.length) - 1]();
  };
}

function event(type, { id = 1, state = 'active', email = EMAIL, at = NOW, form } = {}) {
  return {
    id: randomUUID(),
    type,
    created: new Date(at).toISOString(),
    data: { subscriber: { id, state, email_address: email }, ...(form && { form: { id: form } }) },
  };
}
const joined = (options) =>
  event('subscriber.subscribed_to_form', { state: 'inactive', form: BOOK_FORM_ID, ...options });
const activated = (options) => event('subscriber.activated', options);

const sign = (body, { secret = SECRET, at = clock } = {}) => {
  const t = Math.floor(at / 1000);
  return `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${body}`).digest('hex')}`;
};

async function post(
  events,
  {
    signature,
    body = JSON.stringify({ delivery_id: 1, events }),
    fetch = resend(ok),
    env = ENV,
  } = {},
) {
  const header = signature === undefined ? sign(body) : signature;
  const request = new Request('https://epsilonchess.org/api/kit-webhook', {
    method: 'POST',
    body,
    headers: header ? { 'x-kit-signature': header } : {},
  });
  const response = await handleKitWebhook(request, {
    store,
    env,
    fetch,
    now: () => clock,
    sleep: async (ms) => {
      clock += ms;
    },
    log: (level, name, fields) => logs.push({ level, name, ...fields }),
  });
  return response.status;
}
const logged = (name) => logs.filter((entry) => entry.name === name);

test('rejects unsigned, forged, altered and replayed requests without acting', async () => {
  const events = [joined({ state: 'active' })];
  const body = JSON.stringify({ delivery_id: 1, events });
  for (const signature of [
    null,
    'nonsense',
    't=,v1=',
    `t=${NOW / 1000}`,
    `t=${NOW / 1000},v1=zz`,
    sign(body, { secret: 'wrong' }),
    sign(body + ' '),
    sign(body, { at: NOW - 301_000 }),
    sign(body, { at: NOW + 301_000 }),
    sign(body).replace(/t=\d+/, `t=${NOW / 1000 + 1}`),
  ]) {
    assert.equal(await post(events, { signature }), 401, String(signature));
  }
  assert.equal(sends.length, 0);
  assert.deepEqual((await store.list()).blobs, []);
});

test('accepts either signature during a secret rotation', async () => {
  const events = [joined({ state: 'active' })];
  const body = JSON.stringify({ delivery_id: 1, events });
  const signature = `${sign(body, { secret: 'new' })},${sign(body).split(',')[1]}`;
  assert.equal(await post(events, { signature }), 200);
  assert.equal(sends.length, 1);
});

test('refuses to run without complete configuration', async () => {
  for (const name of Object.keys(ENV)) {
    assert.equal(await post([joined({ state: 'active' })], { env: { ...ENV, [name]: '' } }), 503);
    assert.deepEqual(logs.at(-1).missing, [name]);
  }
  assert.equal(await post([], { env: { ...ENV, BOOK_DELIVERY_URL: 'https://example.com/' } }), 503);
  assert.equal(sends.length, 0);
});

test('sends one complete email when a book reader confirms', async () => {
  assert.equal(await post([joined()]), 200);
  assert.equal(sends.length, 0, 'not before confirmation');
  assert.equal(await post([activated({ at: NOW + 60_000 })]), 200);
  assert.equal(sends.length, 1);
  const [{ url, headers, body }] = sends;
  assert.equal(url, 'https://api.resend.com/emails');
  assert.equal(headers['idempotency-key'], 'chess-made-simple/1');
  assert.equal(body.from, 'Epsilon Chess <chess@madebyepsilon.com>');
  assert.deepEqual(body.to, [EMAIL]);
  assert.equal(body.subject, 'Your free copy of Chess Made Simple');
  assert.equal(body.reply_to, 'nate@epsilonchess.org');
  assert.equal(body.html.split(`href="${URL_WITH_KEY}"`).length - 1, 7);
  assert.equal(body.text.split(URL_WITH_KEY).length - 1, 7);
  assert.equal(logged('book_email_sent')[0].subscriberId, 1);
});

test('sends when the events arrive out of order, and to an already confirmed reader', async () => {
  await post([activated({ at: NOW + 60_000 })]);
  assert.equal(sends.length, 0);
  await post([joined()]);
  assert.equal(sends.length, 1);
  await post([joined({ id: 2, state: 'active' })]);
  assert.equal(sends.length, 2);
});

test('ignores other forms, other events and confirmations older than the signup', async () => {
  await post([activated({ at: NOW - 60_000 })]);
  await post([joined()]);
  await post([joined({ id: 2, form: 10170855, state: 'active' })]);
  await post([activated({ id: 2 })]);
  await post([event('subscriber.created', { id: 3 })]);
  assert.equal(sends.length, 0);
});

test('never sends twice for repeat confirmations or Kit retries', async () => {
  const events = [joined({ state: 'active' })];
  await post(events);
  await post(events);
  clock += 48 * 3600_000;
  await post([joined({ state: 'active', at: clock }), activated({ at: clock })]);
  assert.equal(sends.length, 1);
  assert.equal(logged('book_email_already_sent').length, 3);
});

test('sends once when deliveries race', async () => {
  const events = [joined({ state: 'active' })];
  const statuses = await Promise.all(
    Array.from({ length: 6 }, () =>
      post(events, {
        fetch: async (...args) => {
          await new Promise((resolve) => setTimeout(resolve, 50));
          return resend(ok)(...args);
        },
      }),
    ),
  );
  assert.equal(sends.length, 1);
  assert.ok(statuses.includes(200));
  assert.ok(statuses.every((status) => status === 200 || status === 503));
});

test('recovers a send whose record was lost, reusing the idempotency key', async () => {
  await store.setJSON('delivery/1', { status: 'sending', at: NOW });
  const events = [joined({ state: 'active' })];
  assert.equal(await post(events), 503, 'may still be running');
  clock += 30_000;
  assert.equal(await post(events), 200);
  assert.equal(sends.length, 1);
  assert.equal(sends[0].headers['idempotency-key'], 'chess-made-simple/1');
});

test('a sender change between attempts never sends the book twice', async () => {
  // The previous release sent from the old address and Resend accepted it, but the reply was lost.
  const accepted = new Map();
  let previousRelease = true;
  const provider = async (url, init) => {
    const body = JSON.parse(init.body);
    if (previousRelease) body.from = 'Epsilon Chess <chess@mail.epsilonchess.org>';
    const sealed = JSON.stringify(body);
    const key = init.headers['idempotency-key'];
    if (accepted.has(key) && accepted.get(key) !== sealed)
      return fail(409, 'invalid_idempotent_request')();
    accepted.set(key, sealed);
    if (previousRelease) throw new Error('lost reply');
    return ok();
  };
  const events = [joined({ state: 'active' })];
  assert.equal(await post(events, { fetch: provider }), 503);
  previousRelease = false;
  clock += 30_000;
  assert.equal(await post(events, { fetch: provider }), 200);
  assert.equal(accepted.size, 1);
  assert.equal(logged('book_email_duplicate').length, 1);
  assert.equal((await store.get('delivery/1', { type: 'json' })).status, 'sent');
  assert.equal(await post(events, { fetch: provider }), 200);
  assert.equal(logged('book_email_already_sent').length, 1);
});

test('a stale claim can be taken over only once', async () => {
  await store.setJSON('delivery/1', { status: 'sending', at: NOW - 60_000 });
  const events = [joined({ state: 'active' })];
  await Promise.all(Array.from({ length: 4 }, () => post(events)));
  assert.equal(sends.length, 1);
});

test('retries transient failures with growing delays and one idempotency key', async () => {
  const timeout = () => {
    throw new DOMException('slow', 'TimeoutError');
  };
  assert.equal(
    await post([joined({ state: 'active' })], {
      fetch: resend(fail(500, 'application_error'), timeout, ok),
    }),
    200,
  );
  assert.equal(sends.length, 3);
  assert.equal(new Set(sends.map(({ headers }) => headers['idempotency-key'])).size, 1);
  assert.equal(clock - NOW, 2000);
  assert.equal(logged('book_email_retrying').length, 2);
});

test('hands a longer outage to Kit, whose retry then succeeds', async () => {
  const events = [joined({ state: 'active' })];
  assert.equal(await post(events, { fetch: resend(fail(429, 'rate_limit_exceeded')) }), 503);
  assert.equal(sends.length, 3);
  assert.equal(logged('book_email_failed_will_retry')[0].subscriberId, 1);
  clock += 30_000;
  assert.equal(
    await post(events, {
      fetch: async (...args) => {
        sends.push(args);
        return ok();
      },
    }),
    200,
  );
  assert.equal(sends.length, 4);
});

test('does not wait past Kit’s response limit', async () => {
  const slow = fail(429, 'rate_limit_exceeded', { 'retry-after': '30' });
  assert.equal(await post([joined({ state: 'active' })], { fetch: resend(slow) }), 503);
  assert.equal(sends.length, 1);
  assert.equal(clock, NOW);
});

test('logs permanent failures with the subscriber id and no address', async () => {
  assert.equal(
    await post([joined({ id: 7, state: 'active' })], {
      fetch: resend(fail(422, 'invalid_parameter')),
    }),
    200,
  );
  assert.equal(await post([joined({ id: 8, state: 'active', email: 'a@b.com, c@d.com' })]), 200);
  assert.deepEqual(
    logged('book_email_failed_permanently').map(({ level, subscriberId }) => [level, subscriberId]),
    [
      ['error', 7],
      ['error', 8],
    ],
  );
  assert.equal(sends.length, 1);
  assert.doesNotMatch(JSON.stringify(logs), /@|re_test|whsec|kkkk/);
});

test('leaves account problems to Kit’s retries', async () => {
  for (const [id, status, name] of [
    [1, 403, 'suspended_api_key'],
    [2, 429, 'daily_quota_exceeded'],
  ]) {
    sends = [];
    assert.equal(
      await post([joined({ id, state: 'active' })], { fetch: resend(fail(status, name)) }),
      503,
    );
    assert.equal(sends.length, 1);
  }
});

test('one bad event does not block the rest of a batch', async () => {
  assert.equal(
    await post([
      null,
      { type: 'subscriber.activated' },
      joined({ id: 1.5 }),
      joined({ id: 9, state: 'active' }),
    ]),
    200,
  );
  assert.equal(sends.length, 1);
  assert.equal(await post(null, { body: 'not json' }), 400);
});

test('older events cannot replace the newest signup or confirmation', async () => {
  await post([
    joined(),
    joined({ at: NOW - 2000, state: 'active' }),
    activated({ at: NOW - 1000 }),
  ]);
  assert.equal(sends.length, 0);
  await post([
    activated({ id: 2 }),
    activated({ id: 2, at: NOW - 2000 }),
    joined({ id: 2, at: NOW - 1000 }),
  ]);
  assert.equal(sends.length, 1);
});

test('retrying a stale claim never extends the idempotency window', async () => {
  await store.setJSON('delivery/1', { status: 'sending', at: NOW - 86_340_000 });
  const events = [joined({ state: 'active' })];
  assert.equal(await post(events, { fetch: resend(fail(500, 'application_error')) }), 503);
  const attempts = sends.length;
  clock += 120_000;
  assert.equal(await post(events), 200);
  assert.equal(sends.length, attempts);
  assert.equal(logged('book_email_needs_review')[0].subscriberId, 1);
});

import { poll } from '../lib/book-poll.mjs';

const polling = {
  ...ENV,
  BOOK_DELIVERY_MODE: 'poll',
  NEWSLETTER_KIT_API_KEY: 'test-key',
  BOOK_POLL_START: new Date(NOW).toISOString(),
};
const reader = (id, at = NOW) => ({
  id,
  added_at: new Date(at).toISOString(),
  state: 'active',
  email_address: EMAIL,
});
const page = (subscribers, cursor = null) =>
  Response.json({ subscribers, pagination: { has_next_page: !!cursor, end_cursor: cursor } });
function runPoll(kit, env = polling, send = resend(ok)) {
  return poll({
    env,
    open: () => store,
    now: () => clock,
    sleep: async (ms) => {
      clock += ms;
    },
    log: (level, event, fields) => logs.push({ level, name: event, ...fields }),
    fetch: (url, options) => (url instanceof URL ? kit(url, options) : send(url, options)),
  });
}

test('disabled by default, check mode only reads Kit and redacts errors', async () => {
  let calls = 0;
  const kit = (url, options) => {
    calls++;
    assert.equal(url.pathname, '/v4/forms/10360724/subscribers');
    assert.equal(url.searchParams.get('status'), 'active');
    assert.equal(options.headers['X-Kit-Api-Key'], polling.NEWSLETTER_KIT_API_KEY);
    return page([reader(1)]);
  };
  await runPoll(kit, ENV);
  const check = {
    BOOK_DELIVERY_MODE: 'check',
    NEWSLETTER_KIT_API_KEY: polling.NEWSLETTER_KIT_API_KEY,
  };
  await runPoll(kit, check);
  await runPoll(() => new Response(EMAIL, { status: 401 }), check);
  assert.equal(calls, 1);
  assert.equal(logged('book_poll_access_ok').length, 1);
  assert.equal(logged('book_poll_http_error')[0].status, 401);
  assert.equal(await store.get('poll/v1'), null);
  assert.equal(sends.length, 0);
  assert.doesNotMatch(JSON.stringify(logs), /@|test-key/);
});

test('resumes pagination after outage and catches late confirmations without backfill', async () => {
  const cursors = [];
  let active = false;
  const kit = (url) => {
    const cursor = url.searchParams.get('after');
    cursors.push(cursor);
    if (!cursor)
      return page(
        [reader(1, NOW - 1), { ...reader(2), state: active ? 'active' : 'inactive' }],
        'next+',
      );
    return cursors.length === 2 ? new Response(null, { status: 503 }) : page([reader(3)]);
  };
  await runPoll(kit);
  assert.equal(sends.length, 0);
  await runPoll(kit);
  active = true;
  clock += 7 * 86400000;
  await runPoll(kit);
  assert.deepEqual(cursors, [null, 'next+', 'next+', null, 'next+']);
  assert.deepEqual(
    sends.map((s) => s.headers['idempotency-key']),
    ['chess-made-simple/3', 'chess-made-simple/2'],
  );
});

test('overlapping polls share webhook claims and retry outages on the next scan', async () => {
  const kit = () => page([reader(1)]);
  await runPoll(kit, polling, resend(fail(500, 'application_error')));
  assert.equal(sends.length, 3);
  clock += 300000;
  await Promise.all([runPoll(kit), runPoll(kit)]);
  await post([activated(), joined()]);
  assert.equal(sends.length, 4);
  await runPoll(kit, { ...polling, BOOK_POLL_START: new Date(NOW - 1).toISOString() });
  assert.equal(logged('book_poll_start_changed').length, 1);
});

test('future activation and malformed cutoffs never read or send, invalid cursors restart safely', async () => {
  let calls = 0;
  const kit = (url) => {
    calls++;
    if (url.searchParams.has('after')) return new Response(null, { status: 422 });
    return page([reader(1)], 'expired');
  };
  for (const start of ['invalid', new Date(NOW + 1000).toISOString()]) {
    await runPoll(kit, { ...polling, BOOK_POLL_START: start });
  }
  assert.equal(calls, 0);
  await runPoll(kit);
  await runPoll(kit);
  assert.equal(calls, 4);
  assert.equal(sends.length, 1);
});

test('both entry points refuse previews and unpublished production even when enabled', async () => {
  const { default: scheduled } = await import('../functions/book-poll.mjs');
  const { default: webhook } = await import('../functions/kit-webhook.mjs');
  const original = process.env.BOOK_DELIVERY_MODE;
  const originalKey = process.env.NEWSLETTER_KIT_API_KEY;
  const originalFetch = globalThis.fetch;
  let calls = 0;
  try {
    globalThis.fetch = () => {
      calls++;
      throw new Error('unexpected network request');
    };
    process.env.NEWSLETTER_KIT_API_KEY = 'test-key';
    for (const deploy of [
      { context: 'deploy-preview', published: true },
      { context: 'production', published: false },
      { context: 'production' },
    ]) {
      process.env.BOOK_DELIVERY_MODE = 'check';
      await scheduled(null, { deploy });
      process.env.BOOK_DELIVERY_MODE = 'poll';
      await scheduled(null, { deploy });
      process.env.BOOK_DELIVERY_MODE = 'webhook';
      assert.equal((await webhook(null, { deploy })).status, 503);
    }
    assert.equal(calls, 0);
  } finally {
    globalThis.fetch = originalFetch;
    if (originalKey === undefined) delete process.env.NEWSLETTER_KIT_API_KEY;
    else process.env.NEWSLETTER_KIT_API_KEY = originalKey;
    if (original === undefined) delete process.env.BOOK_DELIVERY_MODE;
    else process.env.BOOK_DELIVERY_MODE = original;
  }
});

import { signup, drain } from '../lib/signup.mjs';
import { eventLog } from '../lib/signup-context.mjs';

const origin = 'https://epsilonchess.org';
const safe = 'delivered@resend.dev';
function flow(initial, options = {}) {
  const calls = [];
  let row = initial ? { id: 8, state: initial, email_address: safe } : null;
  const ctx = {
    store,
    ip: '192.0.2.1',
    env: { ...polling, BOOK_SIGNUP_SECRET: 's'.repeat(43) },
    now: () => clock,
    sleep: async (ms) => {
      clock += ms;
    },
    log: (level, name) => logs.push({ level, name }),
    fetch: async (target, init) => {
      const url = new URL(target);
      calls.push(init.method + ' ' + url.pathname);
      if (url.hostname === 'api.resend.com') {
        sends.push({ body: JSON.parse(init.body), headers: init.headers });
        return options.failSend ? fail(503, 'temporary')() : ok();
      }
      assert.equal(url.hostname, 'api.kit.com');
      assert.equal(url.pathname, '/v4/subscribers');
      if (options.failKit) throw new Error(safe);
      if (init.method === 'POST') {
        assert.deepEqual(JSON.parse(init.body), { email_address: safe, state: 'active' });
        row ??= { id: 8, email_address: safe, state: 'active' };
        return Response.json({ subscriber: row }, { status: 201 });
      }
      assert.equal(url.searchParams.get('status'), 'all');
      assert.equal(url.searchParams.get('email_address'), safe);
      return Response.json({ subscribers: row ? [row] : [], pagination: { has_next_page: false } });
    },
  };
  function request(path, fields, from = origin) {
    return signup(
      new Request(origin + path, {
        method: 'POST',
        headers: from === null ? {} : { origin: from },
        body: new URLSearchParams(fields),
      }),
      ctx,
    );
  }
  return {
    ctx,
    calls,
    request,
    setState: (state) => {
      row.state = state;
    },
    start: (fields = {}, from) =>
      request('/api/v1/book-signup', { email_address: safe, ...fields }, from),
    proof: () => sends.at(-1).body.text.match(/confirm\/#([\w.-]+)/)[1],
    confirm: (token, consent = 'yes') => request('/api/v1/book-confirm', { token, consent }),
  };
}

test('a missing setting is logged by name, without values or a fallback to the old names', async (t) => {
  const f = flow();
  const complete = f.ctx.env;
  const printed = [];
  t.mock.method(console, 'error', (...args) => printed.push(args.join(' ')));
  f.ctx.log = eventLog;
  const pollWith = (env) =>
    poll({ env, open: () => store, now: () => clock, log: eventLog, fetch: f.ctx.fetch });
  for (const name of ['NEWSLETTER_KIT_API_KEY', 'NEWSLETTER_RESEND_API_KEY']) {
    printed.length = 0;
    f.ctx.env = { ...complete, [name]: undefined, [name.replace('NEWSLETTER_', '')]: 'old-value' };
    assert.equal((await f.start()).status, 503);
    await drain(f.ctx);
    await pollWith(f.ctx.env);
    assert.deepEqual(printed, [
      'signup_misconfigured ' + name,
      'signup_misconfigured ' + name,
      'book_poll_misconfigured ' + name,
    ]);
  }
  printed.length = 0;
  f.ctx.env = { ...complete, BOOK_SIGNUP_SECRET: 'bad-value', BOOK_DELIVERY_URL: 'bad-value' };
  assert.equal((await f.start()).status, 503);
  assert.deepEqual(printed, ['signup_misconfigured BOOK_DELIVERY_URL BOOK_SIGNUP_SECRET']);
  printed.length = 0;
  f.ctx.env = { ...complete, BOOK_DELIVERY_MODE: 'check' };
  assert.equal((await f.start()).status, 503);
  eventLog('error', 'book_email_sent', { subscriberId: 1 });
  assert.deepEqual(
    printed,
    ['book_email_sent'],
    'check mode is silent and other fields are dropped',
  );
  assert.equal(f.calls.length, 0);
});

test('only a deliberate valid POST records consent, creates a subscriber and sends the book once', async () => {
  const f = flow();
  assert.equal((await f.start()).status, 303);
  const proof = f.proof();
  assert.deepEqual(f.calls, ['GET /v4/subscribers', 'POST /emails']);
  const message = sends[0].body;
  assert.equal(message.from, 'Epsilon Chess <chess@madebyepsilon.com>');
  assert.equal(message.reply_to, 'nate@epsilonchess.org');
  assert.ok(message.html.includes(proof));
  assert.ok(!message.text.includes(URL_WITH_KEY));
  const pending = await store.get('signup/' + proof.split('.')[0]);
  assert.ok(!pending.includes(safe) && !pending.includes(proof));
  assert.equal((await f.confirm(proof, 'no')).status, 400);
  assert.equal(
    (await f.confirm(proof.slice(0, -1) + (proof.endsWith('X') ? 'Y' : 'X'))).status,
    400,
  );
  const responses = await Promise.all([f.confirm(proof), f.confirm(proof)]);
  assert.deepEqual(responses.map((r) => r.status).sort(), [303, 400]);
  assert.equal((await f.confirm(proof)).status, 400);
  assert.equal(f.calls.filter((x) => x === 'POST /v4/subscribers').length, 1);
  assert.equal(sends.length, 2);
  assert.ok(sends[1].body.text.includes(URL_WITH_KEY));
  assert.ok(await store.get('consent/8'));
  assert.ok(!JSON.stringify(logs).includes(safe));
  await runPoll(() => page([reader(8)]));
  assert.equal(sends.length, 2);
});

for (const state of ['cancelled', 'bounced', 'complained', 'unknown']) {
  test('suppresses ' + state + ' before sending', async () => {
    const f = flow(state);
    assert.equal((await f.start()).status, 303);
    assert.equal(sends.length, 0);
    assert.deepEqual(f.calls, ['GET /v4/subscribers']);
  });
}

test('state changes after link issuance stop delivery', async () => {
  const f = flow('active');
  await f.start();
  f.setState('cancelled');
  await f.confirm(f.proof());
  assert.equal(sends.length, 1);
  assert.equal(await store.get('delivery/8'), null);
});

test('previous inactive signup gets the requested book after consent without reactivation', async () => {
  const f = flow('inactive');
  await f.start();
  await f.confirm(f.proof());
  assert.ok(await store.get('review/8'));
  assert.ok(!f.calls.includes('POST /v4/subscribers'));
  assert.equal(sends.length, 2);
});

test('blocks cross-site requests, traps, repeated addresses and expired links', async () => {
  const f = flow('active');
  assert.equal((await f.start({}, 'https://example.org')).status, 403);
  await f.start({ website: 'bot' });
  assert.equal(f.calls.length, 0);
  await Promise.all([f.start(), f.start()]);
  assert.equal(sends.length, 1);
  const proof = f.proof();
  clock += 43200000;
  assert.equal((await f.confirm(proof)).status, 400);
  await drain(f.ctx);
  assert.equal((await store.list({ prefix: 'signup/' })).blobs.length, 0);
  await f.start();
  assert.notEqual(f.proof(), proof);
});

const bookSite = 'https://chessmadesimple.org';

test('the book site can post a signup, and readers land on our pages in their language', async () => {
  for (const [from, locale, prefix] of [
    [origin, 'en', ''],
    [bookSite, 'en', ''],
    [bookSite, 'nl', '/nl'],
    [bookSite, 'de', '/de'],
  ]) {
    const f = flow();
    const before = sends.length;
    const inbox = origin + prefix + '/book/check-email/';
    const started = await f.start({ locale, website: '' }, from);
    assert.equal(started.status, 303);
    assert.equal(started.headers.get('location'), inbox);
    assert.equal(sends.length, before + 1);
    assert.ok(sends.at(-1).body.text.includes(origin + prefix + '/book/confirm/#'));
    const repeated = await f.start({ locale }, from);
    assert.equal(repeated.status, 303);
    assert.equal(repeated.headers.get('location'), inbox);
    assert.equal(sends.length, before + 1, 'a repeat sends nothing');
    clock += 3600000;
  }
  const invalid = await flow().start({ locale: 'de', email_address: 'nope' }, bookSite);
  assert.equal(invalid.status, 400);
  assert.equal(await invalid.text(), 'Gib eine gültige E-Mail-Adresse ein.');
});

test('look-alike, null and missing origins cannot sign up', async () => {
  const f = flow();
  for (const from of [
    'http://chessmadesimple.org',
    'https://www.chessmadesimple.org',
    'https://book.chessmadesimple.org',
    'https://chessmadesimple.org.example.com',
    'https://evil-chessmadesimple.org',
    'https://chessmadesimple.org:8443',
    'https://chessmadesimple.org/',
    'https://chessmadesimple.org, https://epsilonchess.org',
    'https://chessmadesimple.com',
    'https://CHESSMADESIMPLE.org',
    'http://epsilonchess.org',
    'https://www.epsilonchess.org',
    'null',
    '',
    null,
  ])
    assert.equal((await f.start({}, from)).status, 403, String(from));
  assert.equal(f.calls.length, 0);
  assert.deepEqual((await store.list()).blobs, []);
});

test('the book site cannot confirm a signup', async () => {
  const f = flow();
  await f.start({}, bookSite);
  const token = f.proof();
  for (const path of ['/api/v1/book-confirm', '/api/book-confirm', '/api/v1/other'])
    assert.equal((await f.request(path, { token, consent: 'yes' }, bookSite)).status, 403, path);
  assert.equal(await store.get('consent/8'), null);
  assert.equal(sends.length, 1);
  assert.equal((await f.confirm(token)).status, 303, 'the reader can still confirm here');
});

test('the hourly limits count each book site reader by IP, and everyone together', async () => {
  const f = flow();
  // Every address is new to Kit.
  f.ctx.fetch = async (target) =>
    new URL(target).hostname === 'api.resend.com'
      ? ok()
      : Response.json({ subscribers: [], pagination: { has_next_page: false } });
  let count = 0;
  const join = (ip) => {
    f.ctx.ip = ip;
    return f.start({ email_address: `reader${count++}@example.com`, locale: 'nl' }, bookSite);
  };
  for (let i = 0; i < 10; i++) assert.equal((await join('192.0.2.1')).status, 303);
  const limited = await join('192.0.2.1');
  assert.equal(limited.status, 429);
  assert.equal(await limited.text(), 'Te veel aanvragen. Probeer het over een uur opnieuw.');
  assert.equal((await join('192.0.2.2')).status, 303, 'another reader is not affected');

  const window = await store.get('signup-window', { type: 'json' });
  assert.equal(window.length, 11);
  const others = Array.from({ length: 488 }, (_, i) => ({
    at: clock,
    client: `client${i}`,
    address: `address${i}`,
  }));
  await store.setJSON('signup-window', [...window, ...others]);
  assert.equal((await join('192.0.2.3')).status, 303, 'signup 500');
  assert.equal((await join('192.0.2.4')).status, 429, 'signup 501');
  clock += 3600000;
  assert.equal((await join('192.0.2.1')).status, 303);
});

const seed = (count, at = clock) =>
  Array.from({ length: count }, (_, i) => ({ at, client: `client${i}`, address: `address${i}` }));
const alerts = () =>
  sends.filter(({ headers }) => /^signup-alert/.test(headers['idempotency-key']));
const alertKinds = () => alerts().map(({ headers }) => headers['idempotency-key'].split('/')[1]);

test('simultaneous signups never pass the overall limit', async () => {
  await store.setJSON('signup-window', seed(498));
  const responses = await Promise.all(
    Array.from({ length: 6 }, (_, i) => {
      const f = flow('cancelled');
      f.ctx.ip = `192.0.2.${i + 1}`;
      f.ctx.fetch = async () =>
        Response.json({ subscribers: [], pagination: { has_next_page: false } });
      return f.start({ email_address: `reader${i}@example.com` });
    }),
  );
  assert.deepEqual(responses.map(({ status }) => status).sort(), [303, 303, 429, 429, 429, 429]);
  assert.equal((await store.get('signup-window', { type: 'json' })).length, 500);
});

test('the 400th and 500th signup in an hour each send one alert an hour, without reader data', async () => {
  const f = flow();
  await store.setJSON('signup-window', seed(399));
  await drain(f.ctx);
  assert.deepEqual(alertKinds(), []);

  await store.setJSON('signup-window', seed(498));
  await f.start();
  await Promise.all([drain(f.ctx), drain(f.ctx)]);
  assert.deepEqual(new Set(alertKinds()), new Set(['warning']));
  assert.equal(new Set(alerts().map(({ headers }) => headers['idempotency-key'])).size, 1);
  sends = [];
  clock += 300000;
  const window = await store.get('signup-window', { type: 'json' });
  await store.setJSON('signup-window', [...window, ...seed(1)]);
  await drain(f.ctx);
  assert.deepEqual(alertKinds(), ['limit']);
  const [{ body }] = alerts();
  assert.deepEqual(body.to, ['nate@epsilonchess.org']);
  assert.match(body.text, /limit of 500/);
  assert.doesNotMatch(
    JSON.stringify(body),
    new RegExp(`${safe}|192\\.0\\.2|client|address|${'k'.repeat(43)}`),
  );

  // Still full: nothing more within the hour, then one more of each.
  for (let i = 0; i < 11; i++) {
    clock += 300000;
    await drain(f.ctx);
  }
  assert.equal(alerts().length, 1);
  clock += 300000;
  await store.setJSON('signup-window', seed(500));
  await drain(f.ctx);
  assert.deepEqual(alertKinds().sort(), ['limit', 'limit', 'warning']);
});

test('an alert still sees a peak that ended before the scheduled run', async () => {
  const f = flow();
  await store.setJSON('signup-window', [...seed(499, clock - 3599000), ...seed(1)]);
  clock += 240000;
  await f.start();
  assert.equal((await store.get('signup-window', { type: 'json' })).length, 501);
  await drain(f.ctx);
  assert.deepEqual(alertKinds().sort(), ['limit', 'warning']);
});

test('signups spread over more than an hour send no alert', async () => {
  const f = flow();
  await store.setJSON('signup-window', [...seed(399, clock - 3600000), ...seed(399)]);
  await drain(f.ctx);
  assert.deepEqual(alertKinds(), []);
});

test('a failed alert is retried and never affects signups or the retry queue', async () => {
  const options = { failSend: true };
  const f = flow(null, options);
  await f.start();
  await store.setJSON('signup-window', seed(500));
  clock += 300000;
  options.failSend = false;
  const { fetch: provider } = f.ctx;
  const attempts = [];
  f.ctx.fetch = async (url, init) => {
    const key = init.headers['idempotency-key'];
    if (!key?.startsWith('signup-alert')) return provider(url, init);
    attempts.push(key);
    throw new Error('offline');
  };
  sends = [];
  await drain(f.ctx);
  assert.equal(sends.length, 1, 'the queued confirmation is still sent');
  assert.equal(logged('signup_alert_failed').length, 2);
  await store.setJSON('signup-window', seed(499));
  f.ctx.ip = '192.0.2.9';
  assert.equal((await f.start({ email_address: 'other@example.com' })).status, 303);

  f.ctx.fetch = provider;
  sends = [];
  clock += 300000;
  await drain(f.ctx);
  assert.deepEqual(alertKinds().sort(), ['limit', 'warning']);
  assert.ok(alerts().every(({ headers }) => attempts.includes(headers['idempotency-key'])));
});

test('scheduled retries recover confirmation and Kit outages without replaying consent', async () => {
  const options = { failSend: true };
  const f = flow(null, options);
  await f.start();
  assert.equal(sends.length, 3);
  options.failSend = false;
  clock += 300000;
  await drain(f.ctx);
  assert.equal(sends.length, 4);
  assert.equal(new Set(sends.map((x) => x.headers['idempotency-key'])).size, 1);
  options.failKit = true;
  const proof = f.proof();
  await f.confirm(proof);
  assert.equal((await f.confirm(proof)).status, 400);
  options.failKit = false;
  clock += 300000;
  await drain(f.ctx);
  assert.equal(sends.length, 5);
  assert.equal((await store.list({ prefix: 'signup/' })).blobs.length, 0);
});

test('legacy unversioned book routes remain compatible aliases', async () => {
  const f = flow(null);
  assert.equal((await f.request('/api/book-signup', { email_address: safe })).status, 303);
  const proof = f.proof();
  assert.equal(
    (await f.request('/api/book-confirm', { token: proof, consent: 'yes' })).status,
    303,
  );
  assert.ok(await store.get('consent/8'));
});

test('book flow stays in the reader’s language, including retries', async () => {
  const options = {};
  const f = flow(null, options);
  const started = await f.start({ locale: 'de' });
  assert.equal(started.headers.get('location'), origin + '/de/book/check-email/');
  assert.equal(sends[0].body.subject, 'Bestätige deine Anmeldung und erhalte Chess Made Simple');
  assert.ok(sends[0].body.text.includes(origin + '/de/book/confirm/#'));
  options.failSend = true;
  const confirmed = await f.confirm(f.proof());
  assert.equal(confirmed.headers.get('location'), origin + '/de/book/confirmed/');
  assert.equal((await store.get('delivery/8', { type: 'json' })).locale, 'de');
  options.failSend = false;
  clock += 3600000;
  await drain(f.ctx);
  const book = sends.at(-1);
  assert.equal(book.body.subject, 'Dein kostenloses Exemplar von Chess Made Simple');
  assert.ok(book.body.text.includes(URL_WITH_KEY.replace('/book/', '/de/book/')));
  assert.ok(
    sends
      .filter(({ headers }) => headers['idempotency-key'] === book.headers['idempotency-key'])
      .every(({ body }) => JSON.stringify(body) === JSON.stringify(book.body)),
    'one idempotency key, one message',
  );
  const invalid = await f.start({ locale: 'nl', email_address: 'nope' });
  assert.equal(await invalid.text(), 'Vul een geldig e-mailadres in.');
});
