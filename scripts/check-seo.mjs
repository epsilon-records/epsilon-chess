import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import assert from 'node:assert/strict';

const root = path.resolve('public');
const site = 'https://epsilonchess.org';
const toml = fs.readFileSync('netlify.toml', 'utf8');

const htmlFiles = [];
function walk(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full);
    else if (entry.name.endsWith('.html')) htmlFiles.push(full);
  }
}
walk(root);

const relOf = (file) => path.relative(root, file).split(path.sep).join('/');
const urlFor = (rel) => {
  if (rel === 'index.html') return `${site}/`;
  if (rel.endsWith('/index.html')) return `${site}/${rel.slice(0, -'index.html'.length)}`;
  return `${site}/${rel}`;
};
const localFor = (url) => {
  const pathname = new URL(url).pathname;
  if (pathname === '/') return path.join(root, 'index.html');
  const candidate = path.join(root, pathname.slice(1));
  return [candidate, path.join(candidate, 'index.html'), `${candidate}.html`].find((p) => fs.existsSync(p));
};

const titles = new Map();
const descriptions = new Map();
const indexableUrls = new Set();
const privatePages = new Set([
  '404.html',
  'book/index.html',
  'book/check-email/index.html',
  'book/confirm/index.html',
  'book/confirmed/index.html',
  'newsletter/index.html',
  'newsletter/check-email/index.html',
  'newsletter/confirm/index.html',
  'newsletter/confirmed/index.html',
  'newsletter/unsubscribe/index.html',
  'newsletter/unsubscribed/index.html',
]);

for (const file of htmlFiles) {
  const rel = relOf(file);
  const s = fs.readFileSync(file, 'utf8');
  const title = s.match(/<title>([^<]+)<\/title>/)?.[1]?.trim();
  const description = s.match(/<meta name="description" content="([^"]+)">/)?.[1]?.trim();
  assert.ok(title, `${rel}: missing title`);
  assert.ok(description, `${rel}: missing meta description`);
  assert.ok(!titles.has(title), `${rel}: duplicate title also used by ${titles.get(title)}`);
  assert.ok(!descriptions.has(description), `${rel}: duplicate description also used by ${descriptions.get(description)}`);
  titles.set(title, rel);
  descriptions.set(description, rel);

  const expectedUrl = urlFor(rel);
  if (rel === '404.html') {
    assert.doesNotMatch(s, /<link rel="canonical"/, '404 page should not declare a canonical URL');
  } else {
    assert.equal(s.match(/<link rel="canonical" href="([^"]+)">/)?.[1], expectedUrl, `${rel}: self-referencing canonical`);
  }

  if (privatePages.has(rel)) {
    assert.match(s, /<meta name="robots" content="noindex">/, `${rel}: expected noindex`);
  } else {
    assert.doesNotMatch(s, /noindex/i, `${rel}: public page should be indexable`);
    indexableUrls.add(expectedUrl);
  }

  assert.match(s, /<meta name="theme-color" content="#c6f432">/, `${rel}: theme-color`);
  for (const icon of ['/favicon.ico', '/favicon.svg', '/apple-touch-icon.png', '/site.webmanifest']) {
    assert.ok(s.includes(`href="${icon}"`), `${rel}: missing ${icon} link`);
  }
  assert.ok(s.includes('<link rel="author" href="/humans.txt" type="text/plain">'), `${rel}: humans.txt author link`);
  assert.match(s, /<meta property="og:type" content="website">/, `${rel}: og:type`);
  assert.match(s, /<meta property="og:site_name" content="Epsilon Chess">/, `${rel}: og:site_name`);
  assert.equal(s.match(/<meta property="og:title" content="([^"]+)">/)?.[1], title, `${rel}: og:title`);
  assert.equal(s.match(/<meta property="og:description" content="([^"]+)">/)?.[1], description, `${rel}: og:description`);
  assert.equal(s.match(/<meta property="og:url" content="([^"]+)">/)?.[1], expectedUrl, `${rel}: og:url`);
  const ogImage = s.match(/<meta property="og:image" content="([^"]+)">/)?.[1];
  assert.ok(ogImage && ogImage.startsWith('https://') && localFor(ogImage), `${rel}: absolute og:image`);
  assert.match(s, /<meta property="og:image:width" content="\d+">/, `${rel}: og:image:width`);
  assert.match(s, /<meta property="og:image:height" content="\d+">/, `${rel}: og:image:height`);
  assert.ok(s.match(/<meta property="og:image:alt" content="[^"]+">/), `${rel}: og:image:alt`);
  assert.match(s, /<meta name="twitter:card" content="summary_large_image">/, `${rel}: twitter:card`);
  assert.equal(s.match(/<meta name="twitter:title" content="([^"]+)">/)?.[1], title, `${rel}: twitter:title`);
  assert.equal(s.match(/<meta name="twitter:description" content="([^"]+)">/)?.[1], description, `${rel}: twitter:description`);
  const twitterImage = s.match(/<meta name="twitter:image" content="([^"]+)">/)?.[1];
  assert.ok(twitterImage && twitterImage.startsWith('https://') && localFor(twitterImage), `${rel}: absolute twitter:image`);
  assert.ok(s.match(/<meta name="twitter:image:alt" content="[^"]+">/), `${rel}: twitter:image:alt`);

  assert.match(s, /<a class="skip" href="#main">Skip to content<\/a>/, `${rel}: skip link`);
  assert.match(s, /<main id="main"/, `${rel}: main landmark target`);
  assert.equal((s.match(/<h1\b/g) || []).length, 1, `${rel}: exactly one h1`);
  let previous = 0;
  for (const match of s.matchAll(/<h([1-6])\b/g)) {
    const level = Number(match[1]);
    assert.ok(level <= previous + 1, `${rel}: skipped heading level h${level} after h${previous}`);
    previous = level;
  }

  for (const tag of s.matchAll(/<img\b[^>]*>/g)) {
    const img = tag[0];
    assert.match(img, /\bwidth="\d+"/, `${rel}: image width ${img}`);
    assert.match(img, /\bheight="\d+"/, `${rel}: image height ${img}`);
    assert.match(img, /\balt="[^"]+"/, `${rel}: image alt ${img}`);
    if (img.includes('fetchpriority="high"')) {
      assert.doesNotMatch(img, /\bloading="lazy"/, `${rel}: LCP image must not lazy-load`);
    } else {
      assert.match(img, /\bloading="lazy"/, `${rel}: non-LCP image should lazy-load ${img}`);
    }
  }

  for (const tag of s.matchAll(/<form\b[^>]*>/g)) {
    assert.match(tag[0], /\baction="[^"]+"/, `${rel}: form action`);
    assert.match(tag[0], /\bmethod="post"/i, `${rel}: form method`);
  }
  for (const tag of s.matchAll(/<input\b[^>]*>/g)) {
    const input = tag[0];
    if (/type="hidden"/.test(input)) continue;
    const id = input.match(/\bid="([^"]+)"/)?.[1];
    assert.ok(id, `${rel}: input needs id for label association`);
    assert.ok(s.includes(`<label for="${id}">`), `${rel}: missing label for ${id}`);
  }
  if (s.includes('id="notice"')) assert.match(s, /<p id="notice" role="status">/, `${rel}: notice status role`);
  if (s.includes('id="message"')) assert.match(s, /<p id="message" role="status">/, `${rel}: message status role`);

  const jsonLdBlocks = [...s.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((m) => m[1]);
  for (const block of jsonLdBlocks) {
    assert.doesNotMatch(block, /[<>]/, `${rel}: JSON-LD must escape angle brackets`);
    const data = JSON.parse(block);
    assert.equal(data['@context'], 'https://schema.org', `${rel}: JSON-LD context`);
    assert.doesNotMatch(block, /aggregateRating|"review"\s*:/i, `${rel}: no invented ratings or reviews`);
  }
  if (rel === 'index.html') {
    assert.ok(jsonLdBlocks.length >= 1, 'homepage structured data');
    const all = jsonLdBlocks.join('');
    for (const type of ['WebSite', 'Organization', 'SoftwareApplication']) assert.ok(all.includes(`"@type":"${type}"`), `homepage JSON-LD ${type}`);
  }
  if (rel === 'privacy/index.html') {
    assert.ok(jsonLdBlocks.length >= 1, 'privacy structured data');
    assert.ok(jsonLdBlocks.join('').includes('"@type":"BreadcrumbList"'), 'privacy BreadcrumbList JSON-LD');
  }
}

// CSP hashes cover the inline JSON-LD blocks; CSS and scripts stay same-origin.
const csp = toml.match(/^\s*Content-Security-Policy\s*=\s*"([^"]+)"/m)?.[1];
assert.ok(csp, 'Missing Content-Security-Policy');
for (const rel of ['index.html', 'privacy/index.html']) {
  const s = fs.readFileSync(path.join(root, rel), 'utf8');
  const block = s.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)?.[1];
  assert.ok(block, `${rel}: JSON-LD block for CSP hash`);
  const hash = crypto.createHash('sha256').update(block, 'utf8').digest('base64');
  assert.ok(csp.includes(`'sha256-${hash}'`), `${rel}: CSP hash for JSON-LD`);
}
for (const directive of ["default-src 'self'", "script-src 'self'", "style-src 'self'", "img-src 'self'", "font-src 'self'", "connect-src 'self'", "object-src 'none'", "base-uri 'self'", "frame-ancestors 'none'", "media-src 'self' blob:"]) {
  assert.ok(csp.includes(directive), `CSP missing ${directive}`);
}
assert.match(csp, /form-action 'self'/, 'CSP form-action');

const headerBlocks = toml.split(/^(?=\[\[)/m)
  .filter((block) => /^\[\[headers\]\]/.test(block.trimStart()))
  .map((block) => Object.fromEntries([...block.matchAll(/^[ \t]*([\w-]+)[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#]+))/gm)]
    .map(([, key, double, single, bare]) => [key, double ?? single ?? bare])));
const headerRule = (match) => headerBlocks.find((rule) => rule.for === match);
const rootHeaders = headerRule('/*');
assert.ok(rootHeaders, 'Missing root header rule');
assert.match(rootHeaders['Strict-Transport-Security'] || '', /^max-age=31536000; includeSubDomains$/, 'HSTS');
assert.equal(rootHeaders['X-Content-Type-Options'], 'nosniff', 'X-Content-Type-Options');
assert.equal(rootHeaders['Referrer-Policy'], 'strict-origin-when-cross-origin', 'Referrer-Policy');
assert.match(rootHeaders['Permissions-Policy'] || '', /camera=\(\), microphone=\(\), geolocation=\(\)/, 'Permissions-Policy');
assert.equal(rootHeaders['X-Frame-Options'], 'DENY', 'X-Frame-Options');
assert.match(rootHeaders['Cache-Control'] || '', /max-age=0/, 'HTML default cache revalidation');
assert.match(headerRule('/fonts/*')?.['Cache-Control'] || '', /immutable/, 'font cache');
assert.match(headerRule('/images/*')?.['Cache-Control'] || '', /max-age=\d+/, 'image cache');
assert.match(headerRule('/book/*')?.['Cache-Control'] || '', /no-cache/, 'book cache');
assert.match(headerRule('/downloads/*')?.['Cache-Control'] || '', /no-store/, 'download cache');
assert.match(toml, /^\s*publish\s*=\s*"\.\.\/public"/m, 'Netlify publishes public/');
contextCheck();
function contextCheck() {
  assert.ok(fs.existsSync(path.join(root, '404.html')), 'Netlify 404 page');
  assert.match(fs.readFileSync(path.join(root, '404.html'), 'utf8'), /<meta name="robots" content="noindex">/, '404 noindex');
  assert.match(toml, /\[\[redirects\]\][\s\S]*?www\.epsilonchess\.org/, 'www to apex redirect');
}

// robots.txt: sitemap URL and explicit AI crawler policy.
const robots = fs.readFileSync(path.join(root, 'robots.txt'), 'utf8');
assert.match(robots, /^User-agent: \*$/m, 'robots wildcard group');
assert.match(robots, /^Allow: \/$/m, 'robots allow public pages');
assert.match(robots, /^Sitemap: https:\/\/epsilonchess\.org\/sitemap\.xml$/m, 'robots sitemap URL');
assert.doesNotMatch(robots, /^Disallow: \/(?:\s|$)/m, 'robots must not block the whole site');
// Crawlers obey only their own group, so evaluate each one separately (RFC 9309).
const robotsGroups = [];
for (const line of robots.split(/\r?\n/)) {
  const [, key, value] = line.replace(/#.*/, '').match(/^\s*([\w-]+)\s*:\s*(.*?)\s*$/) || [];
  if (/^user-agent$/i.test(key)) {
    if (!robotsGroups.length || robotsGroups.at(-1).rules.length) robotsGroups.push({ agents: [], rules: [] });
    robotsGroups.at(-1).agents.push(value.toLowerCase());
  } else if (/^(?:allow|disallow)$/i.test(key)) {
    assert.ok(robotsGroups.length, `robots rule outside a crawler group: ${line}`);
    assert.doesNotMatch(value, /[*$]/, `robots check supports plain path prefixes only: ${line}`);
    robotsGroups.at(-1).rules.push({ allow: /^allow$/i.test(key), path: value });
  }
}
const robotsAllows = (rules, url) => {
  const matches = rules.filter((rule) => rule.path && url.startsWith(rule.path));
  // The longest matching path wins; Allow wins a tie.
  matches.sort((a, b) => b.path.length - a.path.length || Number(b.allow) - Number(a.allow));
  return matches[0]?.allow ?? true;
};
for (const agent of ['*', 'GPTBot', 'OAI-SearchBot', 'ChatGPT-User', 'ClaudeBot', 'Claude-Web', 'PerplexityBot', 'Perplexity-User', 'Google-Extended', 'Applebot-Extended', 'CCBot']) {
  assert.ok(robotsGroups.some((group) => group.agents.includes(agent.toLowerCase())), `robots explicit policy for ${agent}`);
}
for (const agent of new Set(robotsGroups.flatMap((group) => group.agents))) {
  const rules = robotsGroups.filter((group) => group.agents.includes(agent)).flatMap((group) => group.rules);
  for (const url of ['/api/', '/api/newsletter-status']) assert.ok(!robotsAllows(rules, url), `robots ${agent} must exclude ${url}`);
  for (const url of ['/', '/privacy/', '/llms.txt', '/humans.txt']) assert.ok(robotsAllows(rules, url), `robots ${agent} must allow ${url}`);
}

// humans.txt: humanstxt.org sections, served as text/plain from the static root.
const humans = fs.readFileSync(path.join(root, 'humans.txt'), 'utf8');
const [, humansTeam, humansSite] = humans.match(/^\/\* TEAM \*\/\n([\s\S]+?)^\/\* SITE \*\/\n([\s\S]+)$/m) || [];
assert.ok(humansTeam && humansSite, 'humans.txt TEAM and SITE sections');
for (const text of ['Founder/Engineer: Nathaniel Houk', 'Epsilon Records', 'Amsterdam, Netherlands', 'hello@epsilonrecords.com']) {
  assert.ok(humansTeam.includes(text), `humans.txt team: ${text}`);
}
const humansUpdated = humansSite.match(/^Last update: (\d{4})\/(\d{2})\/(\d{2})$/m);
assert.ok(humansUpdated && !Number.isNaN(Date.parse(humansUpdated.slice(1).join('-'))), 'humans.txt last update date');
for (const field of ['Language: English', 'Doctype: HTML5', 'Standards: ', 'Components: ', 'Software: ']) {
  assert.ok(humansSite.includes(field), `humans.txt site: ${field}`);
}

// Emailed tokens are captured before the body, so the skip link's #main cannot replace them.
for (const [page, script] of [
  ['book/index.html', 'book/reader.js'],
  ['book/confirm/index.html', 'book/confirm/confirm.js'],
  ['newsletter/confirm/index.html', 'newsletter/confirm/confirm.js'],
  ['newsletter/unsubscribe/index.html', 'newsletter/unsubscribe/unsubscribe.js'],
]) {
  const head = fs.readFileSync(path.join(root, page), 'utf8').split('</head>')[0];
  assert.ok(head.includes('<script src="/fragment.js"></script>'), `${page}: blocking token capture in head`);
  assert.ok(fs.readFileSync(path.join(root, script), 'utf8').includes('window.emailFragment'), `${script}: uses the captured token`);
}

// sitemap.xml: well-formed and accurate for real public pages.
const sitemap = fs.readFileSync(path.join(root, 'sitemap.xml'), 'utf8');
assert.match(sitemap, /^<\?xml version="1\.0" encoding="UTF-8"\?>/, 'sitemap XML declaration');
assert.match(sitemap, /<urlset xmlns="http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9">/, 'sitemap namespace');
const sitemapLocs = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]);
assert.equal((sitemap.match(/<url>/g) || []).length, sitemapLocs.length, 'sitemap opening url tags');
assert.equal((sitemap.match(/<\/url>/g) || []).length, sitemapLocs.length, 'sitemap closing url tags');
assert.equal(new Set(sitemapLocs).size, sitemapLocs.length, 'sitemap duplicates');
assert.deepEqual(new Set(sitemapLocs), indexableUrls, 'sitemap matches indexable pages');
for (const loc of sitemapLocs) {
  assert.ok(loc.startsWith(`${site}/`), `sitemap canonical host ${loc}`);
  assert.ok(localFor(loc), `sitemap local target ${loc}`);
  assert.doesNotMatch(loc, /newsletter|book|confirm|unsubscribe|404/, `sitemap excludes private page ${loc}`);
}

// Manifest and icons stay consistent with the homepage.
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'site.webmanifest'), 'utf8'));
const home = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
assert.equal(manifest.name, 'Epsilon Chess');
assert.equal(manifest.short_name, 'Epsilon Chess');
assert.equal(manifest.start_url, '/');
assert.equal(manifest.scope, '/');
assert.equal(manifest.display, 'standalone');
assert.equal(manifest.theme_color, home.match(/<meta name="theme-color" content="([^"]+)">/)?.[1], 'manifest theme-color');
const pngSize = (file) => {
  const bytes = fs.readFileSync(file);
  assert.equal(bytes.subarray(1, 4).toString('ascii'), 'PNG', `${file} is PNG`);
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
};
for (const icon of manifest.icons) {
  const file = path.join(root, icon.src.replace(/^\//, ''));
  assert.ok(fs.existsSync(file), `manifest icon ${icon.src}`);
  const actual = pngSize(file);
  assert.equal(`${actual.width}x${actual.height}`, icon.sizes, `manifest icon size ${icon.src}`);
  assert.equal(icon.type, 'image/png');
}
const touch = pngSize(path.join(root, 'apple-touch-icon.png'));
assert.equal(`${touch.width}x${touch.height}`, '180x180', 'apple-touch-icon size');
for (const asset of ['favicon.ico', 'favicon.svg', 'icon-192.png', 'icon-512.png']) {
  assert.ok(fs.existsSync(path.join(root, asset)), `missing icon ${asset}`);
}

// llms.txt and llms-full.txt accurately link the site, downloads, docs and license.
const llms = fs.readFileSync(path.join(root, 'llms.txt'), 'utf8');
const llmsFull = fs.readFileSync(path.join(root, 'llms-full.txt'), 'utf8');
assert.match(llms, /^# Epsilon Chess$/m, 'llms heading');
assert.match(llmsFull, /^# Epsilon Chess/m, 'llms-full heading');
for (const text of [llms, llmsFull]) {
  assert.ok(text.includes(`${site}/`), 'llms canonical site');
  assert.ok(text.includes('Chess Made Simple'), 'llms book');
  assert.ok(text.includes('https://github.com/epsilon-records/epsilon-chess'), 'llms source');
  assert.match(text, /GNU General Public License|GPLv3|GPL-3\.0/, 'llms license');
  assert.match(text, /SIL Open Font License/, 'llms font attribution');
  assert.match(text, /docs\/cli\.md/, 'llms CLI docs');
  assert.match(text, /epsilon-engine-macos-universal/, 'llms Mac CLI download');
  assert.match(text, /epsilon-engine-linux-x86_64/, 'llms Linux CLI download');
  assert.match(text, /SHA256SUMS\.txt/, 'llms checksums');
  for (const match of text.matchAll(/https:\/\/epsilonchess\.org[^\s)"'<>]*/g)) {
    const url = match[0].replace(/[.,;]+$/, '');
    assert.ok(localFor(url), `llms local link ${url}`);
  }
}
assert.ok(llms.includes(`${site}/privacy/`), 'llms privacy page');
assert.ok(llms.includes('https://play.epsilonchess.org'), 'llms online play');
assert.ok(llmsFull.includes('2,615–2,686'), 'llms-full strength uncertainty');
assert.ok(llmsFull.includes('Roadmap'), 'llms-full roadmap');

console.log(`SEO checks passed: ${htmlFiles.length} pages, ${sitemapLocs.length} sitemap URLs, ${headerBlocks.length} header rules.`);
