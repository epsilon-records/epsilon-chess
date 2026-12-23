// Runs the real API docs page in Chrome, under the headers from netlify.toml, against a mock API.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { after, before, beforeEach, test } from 'node:test';
import { chromePath, openChrome } from './chrome.mjs';

const root = path.resolve(import.meta.dirname, '../..');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'api/openapi.json'), 'utf8'));
const KEY = 'test-key-"3f9c\\1';
const SECOND_KEY = 'test-key-second-77';
const HOSTILE = '<img src=x onerror="window.injected=true"><script>window.injected=true</script>';
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.json': 'application/json',
  '.svg': 'image/svg+xml',
};
const skip = !chromePath && !process.env.CI && 'Chrome not found; set CHROME_PATH';

function headersFor(url) {
  const toml = fs.readFileSync(path.join(root, 'netlify.toml'), 'utf8');
  const headers = {};
  for (const block of toml.split(/^(?=\[\[)/m).filter((text) => text.startsWith('[[headers]]'))) {
    const prefix = block.match(/^\s*for = "([^"]*)\*"/m)?.[1];
    if (!prefix || !url.startsWith(prefix)) continue;
    for (const [, name, value] of block.matchAll(/^\s*([A-Z][\w-]+) = "([^"]*)"/gm))
      headers[name] = value;
  }
  // The test site is plain HTTP on loopback.
  delete headers['Strict-Transport-Security'];
  return headers;
}

const listen = (handler) =>
  new Promise((resolve) => {
    const server = http.createServer(handler);
    server.listen(0, '127.0.0.1', () =>
      resolve({ server, url: `http://127.0.0.1:${server.address().port}` }),
    );
  });

let site;
let api;
let chrome;
let page;
let siteRequests = [];
let calls = [];
let reply;

before(async () => {
  if (skip) return;
  site = await listen((request, response) => {
    siteRequests.push(`${request.url} ${JSON.stringify(request.headers)}`);
    const url = new URL(request.url, 'http://site').pathname;
    const file = path.join(root, 'public', url.endsWith('/') ? `${url}index.html` : url);
    if (!fs.existsSync(file)) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, {
      ...headersFor(url),
      'Content-Type': TYPES[path.extname(file)] ?? 'application/octet-stream',
    });
    response.end(fs.readFileSync(file));
  });
  api = await listen((request, response) => {
    let body = '';
    request.on('data', (chunk) => {
      body += chunk;
    });
    request.on('end', () => {
      const cors = {
        'Access-Control-Allow-Origin': site.url,
        'Access-Control-Allow-Headers': 'Authorization, Content-Type',
      };
      if (request.method === 'OPTIONS') {
        response.writeHead(204, cors).end();
        return;
      }
      calls.push({ method: request.method, url: request.url, headers: request.headers, body });
      response.writeHead(reply.status, {
        ...cors,
        'Content-Type': 'application/json',
        ...reply.headers,
      });
      response.end(reply.body);
    });
  });
  chrome = await openChrome();
});

after(async () => {
  await chrome?.close();
  for (const { server } of [site, api].filter(Boolean)) {
    server.closeAllConnections();
    server.close();
  }
});

beforeEach(async () => {
  if (skip) return;
  await page?.close();
  siteRequests = [];
  calls = [];
  reply = { status: 200, body: '{"ok":true}' };
  page = await chrome.newPage();
  await open();
  await setBase(api.url);
});

const ready = `document.querySelectorAll('.api-operation').length === ${Object.keys(spec.paths).length} && !document.getElementById('api-key').disabled`;
const text = (id) => page.evaluate(`document.getElementById('${id}').textContent`);
const click = (id) => page.evaluate(`document.getElementById('${id}').click()`);
const session = () => page.evaluate('JSON.stringify(Object.entries(sessionStorage))');

async function open() {
  await page.send('Page.navigate', { url: `${site.url}/api-docs/` });
  await page.waitFor(ready);
}

async function setBase(url) {
  await page.evaluate(
    `(() => { const input = document.getElementById('base-url'); input.value = ${JSON.stringify(url)}; input.dispatchEvent(new Event('change')); })()`,
  );
}

async function enterKey(key, commit = true) {
  await page.evaluate("document.getElementById('api-key').focus()");
  await page.send('Input.insertText', { text: key });
  if (commit) await click('key-save');
}

async function send(operation) {
  const at = `document.querySelector('#operation-${operation} .btn')`;
  await page.evaluate(`${at}.click()`);
  await page.waitFor(
    `!${at}.disabled && document.querySelector('#operation-${operation} .api-status').textContent !== 'Sending…'`,
  );
  return page.evaluate(`document.querySelector('#operation-${operation} .api-status').textContent`);
}

// The key may be in the page's memory, the Authorization header and opted-in session storage only.
async function assertKeyHidden(...keys) {
  const exposed = await page.evaluate(`JSON.stringify({
    html: document.documentElement.outerHTML, text: document.body.innerText,
    values: [...document.querySelectorAll('input, textarea')].map((field) => field.value),
    url: location.href, local: Object.entries(localStorage), cookie: document.cookie, history: history.state, name: window.name,
  })`);
  const events = page.events();
  const logs = events.filter(({ method }) =>
    /^(?:Runtime\.(?:consoleAPICalled|exceptionThrown)|Log\.entryAdded)$/.test(method),
  );
  const urls = events
    .filter(({ method }) => method === 'Network.requestWillBeSent')
    .map(({ params }) => params.request.url);
  const places = {
    exposed,
    logs: JSON.stringify(logs),
    urls: urls.join('\n'),
    siteRequests: siteRequests.join('\n'),
    apiUrls: calls.map(({ url }) => url).join('\n'),
  };
  for (const key of keys) {
    // Each layer of JSON escapes quotes and backslashes again.
    let form = key;
    for (let layer = 0; layer < 4; layer += 1) {
      for (const [place, content] of Object.entries(places))
        assert.ok(!content.includes(form), `key found in ${place}`);
      form = JSON.stringify(form).slice(1, -1);
    }
    assert.ok(
      !urls.some((url) => decodeURIComponent(url).includes(key)),
      'key found in an encoded URL',
    );
  }
  assert.doesNotMatch(places.logs, /Content.Security.Policy|TrustedHTML|exceptionThrown/i);
}

test(
  'every documented route can be sent, and only protected routes get the key',
  { skip },
  async () => {
    assert.equal(await page.evaluate("document.getElementById('api-key').type"), 'password');
    assert.equal(await page.evaluate("document.getElementById('api-key').value"), '');
    assert.equal(
      await page.evaluate("document.getElementById('base-url').defaultValue"),
      'http://127.0.0.1:8787',
    );
    await enterKey(KEY);
    for (const [route, item] of Object.entries(spec.paths)) {
      for (const [method, operation] of Object.entries(item)) {
        calls = [];
        assert.equal(await send(operation.operationId), 'HTTP 200 · Success');
        assert.equal(calls.length, 1);
        const [call] = calls;
        assert.equal(`${call.method} ${call.url}`, `${method.toUpperCase()} ${route}`);
        assert.equal(call.headers.authorization, operation.security ? undefined : `Bearer ${KEY}`);
        assert.equal(call.headers.cookie, undefined);
        assert.equal(call.headers.referer, undefined);
        if (operation.requestBody) {
          const name = operation.requestBody.$ref.split('/').pop();
          assert.deepEqual(
            JSON.parse(call.body),
            spec.components.requestBodies[name].content['application/json'].example,
          );
        }
      }
    }
    await assertKeyHidden(KEY);
  },
);

test('a key stays in memory, and can be replaced and cleared', { skip }, async () => {
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, undefined);

  await enterKey(KEY);
  assert.match(await text('key-status'), /memory only/);
  assert.equal(await session(), '[]');
  await enterKey(SECOND_KEY);
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, `Bearer ${SECOND_KEY}`);
  await assertKeyHidden(KEY, SECOND_KEY);

  await click('key-clear');
  assert.equal(await text('key-status'), 'Key cleared.');
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, undefined);

  // A key that was typed but not confirmed is used, and leaves the input.
  await enterKey(KEY, false);
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, `Bearer ${KEY}`);
  await assertKeyHidden(KEY);

  await open();
  assert.equal(await text('key-status'), 'No key set.');
  await setBase(api.url);
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, undefined);
});

test('session storage is used only when chosen', { skip }, async () => {
  await enterKey(KEY);
  await click('key-remember');
  assert.ok(JSON.parse(await session())[0][1].includes('test-key'));
  await open();
  assert.match(await text('key-status'), /session storage/);
  await send('evaluate');
  assert.equal(calls.at(-1).headers.authorization, `Bearer ${KEY}`);
  await assertKeyHidden(KEY);

  await click('key-remember');
  assert.equal(await session(), '[]');
  await click('key-remember');
  await click('key-clear');
  assert.equal(await session(), '[]');
  await open();
  assert.equal(await text('key-status'), 'No key set.');
});

test('a key is never sent to a different server', { skip }, async () => {
  await enterKey(KEY);
  await page.evaluate(
    `document.getElementById('base-url').value = ${JSON.stringify(api.url.replace('127.0.0.1', 'localhost'))}`,
  );
  assert.match(await send('evaluate'), /^Not sent\./);
  assert.match(await text('key-status'), /base URL changed/);
  assert.equal(calls.length, 0);

  for (const url of [
    'http://example.test',
    'https://user:pw@example.test',
    'https://example.test/?key=1',
    'ftp://127.0.0.1',
    'nope',
  ]) {
    await setBase(url);
    assert.match(await send('evaluate'), /^Not sent\./, url);
    assert.notEqual(await text('base-status'), '');
  }
  assert.equal(calls.length, 0);
});

test('access errors show the status, code, message and advice', { skip }, async () => {
  await enterKey(KEY);
  for (const [status, code, advice] of [
    [401, 'unauthorized', /missing or wrong/],
    [402, 'payment_required', /payment/],
    [403, 'forbidden', /does not allow/],
    [429, 'busy', /Wait a moment.*Retry after: 7\./],
  ]) {
    reply = {
      status,
      body: JSON.stringify({ error: { code, message: `Message for ${status}` } }),
      headers: {
        'Retry-After': '7',
        'Access-Control-Expose-Headers': status === 429 ? 'Retry-After' : '',
      },
    };
    const shown = await send('analyze');
    assert.ok(shown.startsWith(`HTTP ${status} · ${code} · Message for ${status} `), shown);
    assert.match(shown, advice);
  }
  reply = { status: 403, body: '<h1>Blocked</h1>' };
  assert.match(
    await send('analyze'),
    /^HTTP 403 · no error code · The server sent no error message\./,
  );
  await setBase('http://127.0.0.1:1');
  assert.match(await send('analyze'), /^No readable response from http:\/\/127\.0\.0\.1:1\./);
});

test('hostile text and echoed keys are shown safely', { skip }, async () => {
  await enterKey(KEY);
  await page.evaluate(
    `document.getElementById('body-evaluate').value = ${JSON.stringify(HOSTILE)}`,
  );
  for (const status of [200, 401]) {
    for (const body of [
      JSON.stringify({ error: { code: HOSTILE, message: `${HOSTILE} ${KEY}` } }),
      `${HOSTILE} ${KEY}`,
    ]) {
      reply = { status, body };
      await send('evaluate');
      const article = "document.querySelector('#operation-evaluate')";
      assert.equal(await page.evaluate(`${article}.querySelectorAll('img, script').length`), 0);
      assert.ok(
        (await page.evaluate(`${article}.querySelector('.api-result').textContent`)).includes(
          '<img src=x',
        ),
      );
      assert.match(
        await page.evaluate(`${article}.querySelector('.api-result').textContent`),
        /\[API key hidden\]/,
      );
      await assertKeyHidden(KEY);
    }
  }
  assert.equal(await page.evaluate('window.injected'), undefined);
});
