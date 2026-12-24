import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
const root = path.resolve('public');
const required = [
  'index.html',
  '404.html',
  'privacy/index.html',
  'styles.css',
  'fonts.css',
  'theme.js',
  'nav.js',
  'favicon.svg',
  'robots.txt',
  'sitemap.xml',
  'site.webmanifest',
  'llms.txt',
  'humans.txt',
  'images/macos-main.png',
  'fonts/LICENSE.txt',
];
for (const f of required) assert.ok(fs.existsSync(path.join(root, f)), `Missing public/${f}`);
const pages = [];
function walk(d) {
  for (const e of fs.readdirSync(d, { withFileTypes: true })) {
    const p = path.join(d, e.name);
    if (e.isDirectory()) walk(p);
    else if (e.name.endsWith('.html')) pages.push(p);
  }
}
walk(root);
for (const f of pages) {
  const s = fs.readFileSync(f, 'utf8');
  assert.doesNotMatch(
    s,
    /\b(?:iOS|iPadOS|iPhone|iPad|Android|mobile)\b/i,
    `Mobile reference in ${f}`,
  );
  assert.match(s, /<title>[^<]+<\/title>/);
  assert.match(s, /<meta name="viewport"/);
  assert.doesNotMatch(s, /\son[a-z]+\s*=/i);
  for (const m of s.matchAll(/(?:href|src)="(\/[^"#?]*)"/g)) {
    const u = m[1];
    if (u === '/') continue;
    const p = path.join(root, u.slice(1));
    assert.ok(
      [p, path.join(p, 'index.html'), p + '.html'].some(fs.existsSync),
      `${f}: broken ${u}`,
    );
  }
}
const home = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
for (const t of [
  'Epsilon Chess',
  'Epsilon Engine',
  'epsilonchess.org',
  'github.com/epsilon-records/epsilon-chess',
])
  assert.ok(home.includes(t));
assert.ok(!home.includes('epsilonchess.com'), 'Old .com domain remains in homepage');
console.log(`Site checks passed: ${pages.length} pages and required assets.`);
const release = home.match(
  /href="https:\/\/github\.com\/epsilon-records\/epsilon-chess\/releases\/tag\/(v\d+\.\d+\.\d+)"/,
)?.[1];
assert.ok(release, 'Link to the published release notes');
const llms = fs.readFileSync(path.join(root, 'llms.txt'), 'utf8');
for (const file of [
  'epsilon-engine-macos-universal',
  'epsilon-engine-linux-x86_64',
  'SHA256SUMS.txt',
]) {
  const url = `https://github.com/epsilon-records/epsilon-chess/releases/download/${release}/${file}`;
  assert.ok(
    home.includes(`href="${url}"`) && llms.includes(url),
    `Missing release link for ${file}`,
  );
}
for (const [, id] of home.matchAll(/href="#([^"]+)"/g)) {
  assert.ok(home.includes(`id="${id}"`), `Broken homepage fragment #${id}`);
}
// Every alternate host must redirect to the canonical domain, ahead of any path rule.
// Reads active `key = value` lines only, so a commented-out value does not count.
const redirects = fs
  .readFileSync('netlify.toml', 'utf8')
  .split(/^(?=\s*\[)/m)
  .filter((block) => /^\s*\[\[\s*redirects\s*\]\]/.test(block))
  .map((block) =>
    Object.fromEntries(
      [...block.matchAll(/^[ \t]*(\w+)[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#]+))/gm)].map(
        ([, key, double, single, bare]) => [key, double ?? single ?? bare],
      ),
    ),
  );
const alternateHosts = ['www.epsilonchess.org', 'epsilonchess.com', 'www.epsilonchess.com'];
for (const host of alternateHosts) {
  const rule = redirects
    .slice(0, alternateHosts.length)
    .find(({ from }) => from === `https://${host}/*`);
  assert.ok(rule, `Missing redirect for ${host} before path rules`);
  assert.deepEqual(rule, {
    from: `https://${host}/*`,
    to: 'https://epsilonchess.org/:splat',
    status: '301',
    force: 'true',
  });
}
assert.ok(
  !redirects.some(({ from }) => /^(?:https?:)?\/\/epsilonchess\.org(?:\/|$)/.test(from)),
  'Canonical domain must not redirect',
);

// The signup and confirmation destinations have different jobs.
const signup = home.match(/<form class="book-form"[\s\S]*?<\/form>/)?.[0] ?? '';
assert.match(signup, /action="\/api\/v1\/book-signup"/);
assert.match(signup, /method="post"/i);
assert.match(signup, /name="email_address"/);
assert.doesNotMatch(
  signup,
  /\s(?:form)?target(?=[\s=/>])/i,
  'Keep the confirmation flow in the signup tab',
);
const inbox = fs.readFileSync(path.join(root, 'book/check-email/index.html'), 'utf8');
assert.match(inbox, /confirm your subscription/i);
const confirm = fs.readFileSync(path.join(root, 'book/confirm/index.html'), 'utf8');
assert.match(
  confirm,
  /name="referrer" content="same-origin"/,
  'A no-referrer form POST has a null Origin',
);
assert.match(confirm, /action="\/api\/v1\/book-confirm" method="post"/);
assert.match(confirm, /name="consent" value="yes" disabled/);
assert.ok(fs.existsSync(path.join(root, 'book/confirmed/index.html')));
assert.doesNotMatch(inbox + home + llms, /\/book\/#/);
for (const name of [
  'index.html',
  'reader.js',
  'html.bin',
  'epub.bin',
  'pdf.bin',
  'mp3.bin',
  'zip.bin',
]) {
  assert.ok(fs.statSync(path.join(root, 'book', name)).size > 0, 'Missing reader asset ' + name);
}
const reader = fs.readFileSync(path.join(root, 'book/index.html'), 'utf8');
const readerScript = fs.readFileSync(path.join(root, 'book/reader.js'), 'utf8');
for (const source of [home, inbox, reader, readerScript, llms])
  assert.match(source, /Chess Made Simple/);
assert.match(reader, /<a [^>]*id="read"[^>]*>Read in browser<\/a>/);
assert.ok(readerScript.includes("id('read').href = URL.createObjectURL"));
assert.ok(readerScript.includes('forReaderTab(htmlFile)'));
assert.ok(readerScript.includes('/book/edition.css'), 'reader tab can style the blob under CSP');
assert.match(reader, /15 chapters · 35 min 1 sec/);
for (const [asset, button] of [
  ['mp3', 'listen'],
  ['zip', 'chapters'],
]) {
  const bytes = fs.statSync(path.join(root, 'book', asset + '.bin')).size;
  const megabytes = Math.round(bytes / 1_000_000);
  assert.match(reader, new RegExp(`id="${button}"[^>]*>[^<]*\\b${megabytes} MB`));
}
assert.match(reader, /Narrated by Nate Houk/);
assert.match(home, /class="hero-copy"[\s\S]*?class="btn hero-book" href="#book-signup"/);
assert.match(signup, /id="book-signup"/);

assert.doesNotMatch(home + llms, /github[^"\s]+EpsilonChess-[^"\s]+\.(zip|pkg)/i);

// The newsletter signup is default-off and revealed only after /api/v1/newsletter-status opens it.
assert.match(home, /id="newsletter"[^>]*data-newsletter-only[^>]*hidden/);
const newsletter =
  home.match(
    /<form class="book-form"[^>]*action="\/api\/v1\/newsletter-signup"[\s\S]*?<\/form>/,
  )?.[0] ?? '';
assert.match(newsletter, /method="post"/i);
assert.match(newsletter, /name="email_address"/);
assert.match(newsletter, /name="website"/);
assert.doesNotMatch(
  newsletter,
  /\s(?:form)?target(?=[\s=/>])/i,
  'Keep the newsletter flow in the signup tab',
);
assert.match(home, /<script src="\/newsletter\.js" defer><\/script>/);
const newsletterScript = fs.readFileSync(path.join(root, 'newsletter.js'), 'utf8');
assert.match(newsletterScript, /\/api\/v1\/newsletter-status/);
assert.match(newsletterScript, /data-newsletter-only/);
const newsletterInbox = fs.readFileSync(
  path.join(root, 'newsletter/check-email/index.html'),
  'utf8',
);
assert.match(newsletterInbox, /<meta name="robots" content="noindex">/);
assert.match(newsletterInbox, /confirm your[^<]*subscription/i);
const newsletterConfirm = fs.readFileSync(path.join(root, 'newsletter/confirm/index.html'), 'utf8');
assert.match(newsletterConfirm, /<meta name="robots" content="noindex">/);
assert.match(
  newsletterConfirm,
  /name="referrer" content="same-origin"/,
  'A no-referrer form POST has a null Origin',
);
assert.match(newsletterConfirm, /action="\/api\/v1\/newsletter-confirm" method="post"/);
assert.match(newsletterConfirm, /name="consent" value="yes" disabled/);
assert.ok(fs.existsSync(path.join(root, 'newsletter/confirmed/index.html')));
const newsletterStop = fs.readFileSync(
  path.join(root, 'newsletter/unsubscribe/index.html'),
  'utf8',
);
assert.match(newsletterStop, /<meta name="robots" content="noindex">/);
assert.match(newsletterStop, /name="referrer" content="same-origin"/);
assert.match(newsletterStop, /action="\/api\/v1\/newsletter-stop" method="post"/);
assert.match(newsletterStop, /<button[^>]*disabled/);
assert.ok(fs.existsSync(path.join(root, 'newsletter/unsubscribed/index.html')));
const privacy = fs.readFileSync(path.join(root, 'privacy/index.html'), 'utf8');
assert.match(privacy, /data-newsletter-only hidden/);
assert.match(privacy, /<script src="\/newsletter\.js" defer><\/script>/);
assert.doesNotMatch(fs.readFileSync(path.join(root, 'sitemap.xml'), 'utf8'), /newsletter/);

// API docs: same contract as the server, no third-party code, and no way to leak or prefill a key.
const apiDocs = Object.fromEntries(
  ['index.html', 'api-docs.js', 'api-docs.css', 'openapi.json'].map((name) => [
    name,
    fs.readFileSync(path.join(root, 'api-docs', name), 'utf8'),
  ]),
);
assert.equal(
  apiDocs['openapi.json'],
  fs.readFileSync('api/openapi.json', 'utf8'),
  'Run python3 scripts/check_openapi.py --write',
);
const apiPage = apiDocs['index.html'];
for (const [, url] of apiPage.matchAll(
  /<(?:script|link rel="stylesheet")[^>]*\b(?:src|href)="([^"]+)"/g,
))
  assert.match(url, /^\/(?!\/)/, 'API docs load only local code');
assert.doesNotMatch(
  apiPage,
  /<form\b/,
  'Without a form, a key can never be submitted to this site',
);
assert.doesNotMatch(apiPage, /<script(?![^>]*\bsrc=)/, 'API docs have no inline script');
const keyInput = apiPage.match(/<input id="api-key"[^>]*>/)?.[0] ?? '';
assert.match(keyInput, /type="password"/);
assert.match(keyInput, /autocomplete="off"/);
assert.doesNotMatch(keyInput, /\s(?:value|name|placeholder)=/, 'The key input is never prefilled');
assert.match(apiPage, /test or low-privilege key/);
assert.match(apiPage, /no hosted public API yet/);
assert.match(apiPage, /id="base-url"[^>]*value="http:\/\/127\.0\.0\.1:8787"/);
assert.doesNotMatch(
  apiDocs['api-docs.js'],
  /localStorage|console\.|innerHTML|outerHTML|insertAdjacentHTML|document\.(?:write|cookie)|sendBeacon|eval\(/,
);
await import('./check-seo.mjs');
