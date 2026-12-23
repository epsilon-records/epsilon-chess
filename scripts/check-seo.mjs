import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import assert from 'node:assert/strict';
import { build, staleFiles, ENGLISH_ONLY } from './build-locales.mjs';
import { LOCALES, localizePath, t } from '../netlify/lib/i18n.mjs';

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
  return [candidate, path.join(candidate, 'index.html'), `${candidate}.html`].find((p) =>
    fs.existsSync(p),
  );
};

// Pages and text generated from the catalogs must be complete and committed.
const generated = build();
assert.deepEqual(generated.missing, [], 'English text without a catalog entry');
assert.deepEqual(generated.unused, [], 'catalog entries no page uses');
assert.deepEqual(staleFiles(generated.files), [], 'run node scripts/build-locales.mjs');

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
  const locale = LOCALES.find((code) => rel.startsWith(`${code}/`)) ?? 'en';
  const source = locale === 'en' ? rel : rel.slice(locale.length + 1);
  const legal = source === 'privacy/index.html';
  const englishOnly = ENGLISH_ONLY.has(source);
  assert.ok(!englishOnly || locale === 'en', `${rel}: published in English only`);
  const s = fs.readFileSync(file, 'utf8');
  assert.match(s, new RegExp(`<html lang="${locale}"`), `${rel}: html lang`);
  const title = s.match(/<title>([^<]+)<\/title>/)?.[1]?.trim();
  const description = s.match(/<meta name="description" content="([^"]+)">/)?.[1]?.trim();
  assert.ok(title, `${rel}: missing title`);
  assert.ok(description, `${rel}: missing meta description`);
  assert.ok(
    !titles.has(`${locale} ${title}`),
    `${rel}: duplicate title also used by ${titles.get(`${locale} ${title}`)}`,
  );
  assert.ok(
    !descriptions.has(`${locale} ${description}`),
    `${rel}: duplicate description also used by ${descriptions.get(`${locale} ${description}`)}`,
  );
  titles.set(`${locale} ${title}`, rel);
  descriptions.set(`${locale} ${description}`, rel);

  const expectedUrl = urlFor(rel);
  if (source === '404.html') {
    assert.doesNotMatch(s, /<link rel="canonical"/, '404 page should not declare a canonical URL');
  } else {
    assert.equal(
      s.match(/<link rel="canonical" href="([^"]+)">/)?.[1],
      expectedUrl,
      `${rel}: self-referencing canonical`,
    );
  }

  // A Dutch or German privacy URL shows the English text, so only the English page is indexed.
  if (privatePages.has(source) || (legal && locale !== 'en')) {
    assert.match(s, /<meta name="robots" content="noindex">/, `${rel}: expected noindex`);
  } else {
    assert.doesNotMatch(s, /noindex/i, `${rel}: public page should be indexable`);
    indexableUrls.add(expectedUrl);
  }

  const route = '/' + source.replace(/index\.html$/, '');
  const alternates = [
    ...s.matchAll(/<link rel="alternate" hreflang="([^"]+)" href="([^"]+)">/g),
  ].map(([, code, href]) => [code, href]);
  assert.deepEqual(
    alternates,
    legal || englishOnly || source === '404.html'
      ? []
      : [
          ...LOCALES.map((code) => [code, site + localizePath(route, code)]),
          ['x-default', site + route],
        ],
    `${rel}: hreflang alternates`,
  );
  const ogLocale = { en: 'en_US', nl: 'nl_NL', de: 'de_DE' };
  assert.equal(
    s.match(/<meta property="og:locale" content="([^"]+)">/)?.[1],
    ogLocale[locale],
    `${rel}: og:locale`,
  );
  assert.deepEqual(
    [...s.matchAll(/<meta property="og:locale:alternate" content="([^"]+)">/g)].map((m) => m[1]),
    englishOnly ? [] : LOCALES.filter((code) => code !== locale).map((code) => ogLocale[code]),
    `${rel}: og:locale:alternate`,
  );

  // Language selector: real links, so it works without JavaScript. English-only pages have none.
  if (!englishOnly) {
    const selector = s.match(/<nav class="language" aria-label="([^"]+)">([\s\S]*?)<\/nav>/);
    assert.equal(
      selector?.[1],
      t(locale, 'site', 'common.language'),
      `${rel}: language selector label`,
    );
    const selectorRoute = source === '404.html' ? '/' : route;
    const names = { en: 'English', nl: 'Nederlands', de: 'Deutsch' };
    assert.equal(
      selector[2],
      LOCALES.map(
        (code) =>
          `<a href="${localizePath(selectorRoute, code)}" hreflang="${code}" lang="${code}"${code === locale ? ' aria-current="true"' : ''}>${names[code]}</a>`,
      ).join(''),
      `${rel}: language selector links`,
    );
    assert.ok(s.includes('<script src="/language.js"></script>'), `${rel}: language script`);
  }
  assert.equal(
    /<html[^>]* data-negotiate/.test(s),
    ['index.html', 'newsletter/index.html'].includes(rel),
    `${rel}: only English entry pages move visitors`,
  );
  if (legal && locale !== 'en') {
    assert.ok(s.includes(t(locale, 'legal', 'notice')), `${rel}: legal review notice`);
    const body = (html) => html.match(/<div class="privacy-copy"[^>]*>([\s\S]*?)<\/main>/)[1];
    assert.match(
      s,
      /<div class="privacy-copy" data-legal lang="en">/,
      `${rel}: legal text is marked as English`,
    );
    assert.equal(
      body(s),
      body(fs.readFileSync(path.join(root, source), 'utf8')),
      `${rel}: legal text must stay the reviewed English`,
    );
  }

  assert.match(s, /<meta name="theme-color" content="#c6f432">/, `${rel}: theme-color`);
  for (const icon of [
    '/favicon.ico',
    '/favicon.svg',
    '/apple-touch-icon.png',
    '/site.webmanifest',
  ]) {
    assert.ok(s.includes(`href="${icon}"`), `${rel}: missing ${icon} link`);
  }
  assert.ok(
    s.includes('<link rel="author" href="/humans.txt" type="text/plain">'),
    `${rel}: humans.txt author link`,
  );
  assert.match(s, /<meta property="og:type" content="website">/, `${rel}: og:type`);
  assert.match(s, /<meta property="og:site_name" content="Epsilon Chess">/, `${rel}: og:site_name`);
  assert.equal(
    s.match(/<meta property="og:title" content="([^"]+)">/)?.[1],
    title,
    `${rel}: og:title`,
  );
  assert.equal(
    s.match(/<meta property="og:description" content="([^"]+)">/)?.[1],
    description,
    `${rel}: og:description`,
  );
  assert.equal(
    s.match(/<meta property="og:url" content="([^"]+)">/)?.[1],
    expectedUrl,
    `${rel}: og:url`,
  );
  const ogImage = s.match(/<meta property="og:image" content="([^"]+)">/)?.[1];
  assert.ok(
    ogImage && ogImage.startsWith('https://') && localFor(ogImage),
    `${rel}: absolute og:image`,
  );
  assert.match(s, /<meta property="og:image:width" content="\d+">/, `${rel}: og:image:width`);
  assert.match(s, /<meta property="og:image:height" content="\d+">/, `${rel}: og:image:height`);
  assert.ok(s.match(/<meta property="og:image:alt" content="[^"]+">/), `${rel}: og:image:alt`);
  assert.match(
    s,
    /<meta name="twitter:card" content="summary_large_image">/,
    `${rel}: twitter:card`,
  );
  assert.equal(
    s.match(/<meta name="twitter:title" content="([^"]+)">/)?.[1],
    title,
    `${rel}: twitter:title`,
  );
  assert.equal(
    s.match(/<meta name="twitter:description" content="([^"]+)">/)?.[1],
    description,
    `${rel}: twitter:description`,
  );
  const twitterImage = s.match(/<meta name="twitter:image" content="([^"]+)">/)?.[1];
  assert.ok(
    twitterImage && twitterImage.startsWith('https://') && localFor(twitterImage),
    `${rel}: absolute twitter:image`,
  );
  assert.ok(
    s.match(/<meta name="twitter:image:alt" content="[^"]+">/),
    `${rel}: twitter:image:alt`,
  );

  assert.ok(
    s.includes(`<a class="skip" href="#main">${t(locale, 'site', 'common.skip')}</a>`),
    `${rel}: skip link`,
  );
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
    assert.ok(
      s.includes(`${tag[0]}<input type="hidden" name="locale" value="${locale}">`),
      `${rel}: form language`,
    );
  }
  for (const tag of s.matchAll(/<input\b[^>]*>/g)) {
    const input = tag[0];
    if (/type="hidden"/.test(input)) continue;
    const id = input.match(/\bid="([^"]+)"/)?.[1];
    assert.ok(id, `${rel}: input needs id for label association`);
    assert.ok(s.includes(`<label for="${id}">`), `${rel}: missing label for ${id}`);
  }
  if (s.includes('id="notice"'))
    assert.match(s, /<p id="notice" role="status">/, `${rel}: notice status role`);
  if (s.includes('id="message"'))
    assert.match(s, /<p id="message" role="status">/, `${rel}: message status role`);

  const jsonLdBlocks = [
    ...s.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g),
  ].map((m) => m[1]);
  for (const block of jsonLdBlocks) {
    assert.doesNotMatch(block, /[<>]/, `${rel}: JSON-LD must escape angle brackets`);
    const data = JSON.parse(block);
    assert.equal(data['@context'], 'https://schema.org', `${rel}: JSON-LD context`);
    assert.doesNotMatch(
      block,
      /aggregateRating|"review"\s*:/i,
      `${rel}: no invented ratings or reviews`,
    );
  }
  if (source === 'index.html') {
    assert.equal(
      JSON.parse(jsonLdBlocks[0])['@graph'].find((node) => node['@type'] === 'WebSite').inLanguage,
      locale,
      `${rel}: JSON-LD inLanguage`,
    );
    assert.ok(jsonLdBlocks.length >= 1, 'homepage structured data');
    const all = jsonLdBlocks.join('');
    for (const type of ['WebSite', 'Organization', 'SoftwareApplication'])
      assert.ok(all.includes(`"@type":"${type}"`), `homepage JSON-LD ${type}`);
  }
  if (legal) {
    assert.equal(
      JSON.parse(jsonLdBlocks[0])['@graph'].find((node) => node['@type'] === 'WebPage').inLanguage,
      'en',
      `${rel}: legal text is English`,
    );
    assert.ok(jsonLdBlocks.length >= 1, 'privacy structured data');
    assert.ok(
      jsonLdBlocks.join('').includes('"@type":"BreadcrumbList"'),
      'privacy BreadcrumbList JSON-LD',
    );
  }
}

// CSP hashes cover the inline JSON-LD blocks; CSS and scripts stay same-origin.
const csp = toml.match(/^\s*Content-Security-Policy\s*=\s*"([^"]+)"/m)?.[1];
assert.ok(csp, 'Missing Content-Security-Policy');
for (const rel of ['', 'nl/', 'de/'].flatMap((prefix) => [
  `${prefix}index.html`,
  `${prefix}privacy/index.html`,
])) {
  const s = fs.readFileSync(path.join(root, rel), 'utf8');
  const block = s.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)?.[1];
  assert.ok(block, `${rel}: JSON-LD block for CSP hash`);
  const hash = crypto.createHash('sha256').update(block, 'utf8').digest('base64');
  assert.ok(
    csp.includes(`'sha256-${hash}'`),
    `${rel}: add 'sha256-${hash}' to script-src in netlify.toml`,
  );
}
for (const directive of [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self'",
  "img-src 'self'",
  "font-src 'self'",
  "connect-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
  "frame-ancestors 'none'",
  "media-src 'self' blob:",
]) {
  assert.ok(csp.includes(directive), `CSP missing ${directive}`);
}
assert.match(csp, /form-action 'self'/, 'CSP form-action');

const headerBlocks = toml
  .split(/^(?=\[\[)/m)
  .filter((block) => /^\[\[headers\]\]/.test(block.trimStart()))
  .map((block) =>
    Object.fromEntries(
      [...block.matchAll(/^[ \t]*([\w-]+)[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#]+))/gm)].map(
        ([, key, double, single, bare]) => [key, double ?? single ?? bare],
      ),
    ),
  );
const headerRule = (match) => headerBlocks.find((rule) => rule.for === match);
const rootHeaders = headerRule('/*');
assert.ok(rootHeaders, 'Missing root header rule');
assert.match(
  rootHeaders['Strict-Transport-Security'] || '',
  /^max-age=31536000; includeSubDomains$/,
  'HSTS',
);
assert.equal(rootHeaders['X-Content-Type-Options'], 'nosniff', 'X-Content-Type-Options');
assert.equal(rootHeaders['Referrer-Policy'], 'strict-origin-when-cross-origin', 'Referrer-Policy');
assert.match(
  rootHeaders['Permissions-Policy'] || '',
  /camera=\(\), microphone=\(\), geolocation=\(\)/,
  'Permissions-Policy',
);
assert.equal(rootHeaders['X-Frame-Options'], 'DENY', 'X-Frame-Options');
assert.match(rootHeaders['Cache-Control'] || '', /max-age=0/, 'HTML default cache revalidation');
assert.match(headerRule('/fonts/*')?.['Cache-Control'] || '', /immutable/, 'font cache');
assert.match(headerRule('/images/*')?.['Cache-Control'] || '', /max-age=\d+/, 'image cache');
assert.match(headerRule('/book/*')?.['Cache-Control'] || '', /no-cache/, 'book cache');
for (const locale of ['nl', 'de']) {
  assert.equal(
    headerRule(`/${locale}/book/*`)?.['Cache-Control'],
    headerRule('/book/*')['Cache-Control'],
    `${locale} book cache`,
  );
  assert.match(
    toml,
    new RegExp(`from = "/${locale}/\\*"\\s+to = "/${locale}/404\\.html"\\s+status = 404`),
    `${locale} 404 page`,
  );
}
assert.match(headerRule('/downloads/*')?.['Cache-Control'] || '', /no-store/, 'download cache');
// Only the API docs may reach other hosts, and that page gets a stricter policy for everything else.
const docsHeaders = headerRule('/api-docs/*');
assert.deepEqual(
  docsHeaders?.['Content-Security-Policy']?.split('; '),
  [
    "default-src 'none'",
    "base-uri 'none'",
    "object-src 'none'",
    "frame-ancestors 'none'",
    "form-action 'none'",
    "img-src 'self'",
    "script-src 'self'",
    "style-src 'self'",
    "font-src 'self'",
    "manifest-src 'self'",
    "connect-src 'self' https: http://127.0.0.1:* http://localhost:*",
    "require-trusted-types-for 'script'",
    "trusted-types 'none'",
  ],
  'API docs CSP',
);
assert.equal(docsHeaders['Referrer-Policy'], 'no-referrer', 'API docs Referrer-Policy');
assert.match(csp, /connect-src 'self'(?:;|$)/, 'Other pages connect only to this site');
assert.deepEqual(
  headerBlocks.filter((rule) => rule['Content-Security-Policy']).map((rule) => rule.for),
  ['/*', '/api-docs/*'],
  'CSP rules',
);
assert.match(toml, /^\s*publish\s*=\s*"\.\.\/public"/m, 'Netlify publishes public/');
contextCheck();
function contextCheck() {
  assert.ok(fs.existsSync(path.join(root, '404.html')), 'Netlify 404 page');
  assert.match(
    fs.readFileSync(path.join(root, '404.html'), 'utf8'),
    /<meta name="robots" content="noindex">/,
    '404 noindex',
  );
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
    if (!robotsGroups.length || robotsGroups.at(-1).rules.length)
      robotsGroups.push({ agents: [], rules: [] });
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
for (const agent of [
  '*',
  'GPTBot',
  'OAI-SearchBot',
  'ChatGPT-User',
  'ClaudeBot',
  'Claude-Web',
  'PerplexityBot',
  'Perplexity-User',
  'Google-Extended',
  'Applebot-Extended',
  'CCBot',
]) {
  assert.ok(
    robotsGroups.some((group) => group.agents.includes(agent.toLowerCase())),
    `robots explicit policy for ${agent}`,
  );
}
for (const agent of new Set(robotsGroups.flatMap((group) => group.agents))) {
  const rules = robotsGroups
    .filter((group) => group.agents.includes(agent))
    .flatMap((group) => group.rules);
  for (const url of ['/api/', '/api/newsletter-status', '/api/v1/newsletter-status'])
    assert.ok(!robotsAllows(rules, url), `robots ${agent} must exclude ${url}`);
  for (const url of ['/', '/nl/', '/de/', '/privacy/', '/llms.txt', '/humans.txt'])
    assert.ok(robotsAllows(rules, url), `robots ${agent} must allow ${url}`);
}

// humans.txt: humanstxt.org sections, served as text/plain from the static root.
const humans = fs.readFileSync(path.join(root, 'humans.txt'), 'utf8');
const [, humansTeam, humansSite] =
  humans.match(/^\/\* TEAM \*\/\n([\s\S]+?)^\/\* SITE \*\/\n([\s\S]+)$/m) || [];
assert.ok(humansTeam && humansSite, 'humans.txt TEAM and SITE sections');
for (const text of [
  'Founder/Engineer: Nathaniel Houk',
  'Epsilon Records',
  'Amsterdam, Netherlands',
  'hello@epsilonrecords.com',
]) {
  assert.ok(humansTeam.includes(text), `humans.txt team: ${text}`);
}
const humansUpdated = humansSite.match(/^Last update: (\d{4})\/(\d{2})\/(\d{2})$/m);
assert.ok(
  humansUpdated && !Number.isNaN(Date.parse(humansUpdated.slice(1).join('-'))),
  'humans.txt last update date',
);
for (const field of [
  'Language: English',
  'Doctype: HTML5',
  'Standards: ',
  'Components: ',
  'Software: ',
]) {
  assert.ok(humansSite.includes(field), `humans.txt site: ${field}`);
}

// Emailed tokens are captured before the body, so the skip link's #main cannot replace them.
for (const [page, script] of [
  ...['', 'nl/', 'de/'].flatMap((prefix) => [
    [`${prefix}book/index.html`, 'book/reader.js'],
    [`${prefix}book/confirm/index.html`, 'book/confirm/confirm.js'],
    [`${prefix}newsletter/confirm/index.html`, 'newsletter/confirm/confirm.js'],
    [`${prefix}newsletter/unsubscribe/index.html`, 'newsletter/unsubscribe/unsubscribe.js'],
  ]),
]) {
  const head = fs.readFileSync(path.join(root, page), 'utf8').split('</head>')[0];
  assert.ok(
    head.includes('<script src="/fragment.js"></script>'),
    `${page}: blocking token capture in head`,
  );
  assert.ok(
    fs.readFileSync(path.join(root, script), 'utf8').includes('window.emailFragment'),
    `${script}: uses the captured token`,
  );
}

// sitemap.xml: well-formed and accurate for real public pages.
const sitemap = fs.readFileSync(path.join(root, 'sitemap.xml'), 'utf8');
assert.match(sitemap, /^<\?xml version="1\.0" encoding="UTF-8"\?>/, 'sitemap XML declaration');
assert.match(
  sitemap,
  /<urlset xmlns="http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9" xmlns:xhtml="http:\/\/www\.w3\.org\/1999\/xhtml">/,
  'sitemap namespace',
);
const sitemapLocs = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]);
assert.equal(
  (sitemap.match(/<url>/g) || []).length,
  sitemapLocs.length,
  'sitemap opening url tags',
);
assert.equal(
  (sitemap.match(/<\/url>/g) || []).length,
  sitemapLocs.length,
  'sitemap closing url tags',
);
assert.equal(new Set(sitemapLocs).size, sitemapLocs.length, 'sitemap duplicates');
assert.deepEqual(new Set(sitemapLocs), indexableUrls, 'sitemap matches indexable pages');
// Every localized home page lists the same reciprocal alternates.
for (const locale of LOCALES) {
  const entry = sitemap
    .split('</url>')
    .find((part) => part.includes(`<loc>${site}${localizePath('/', locale)}</loc>`));
  assert.deepEqual(
    [
      ...(entry ?? '').matchAll(
        /<xhtml:link rel="alternate" hreflang="([^"]+)" href="([^"]+)"\/>/g,
      ),
    ].map(([, code, href]) => [code, href]),
    [...LOCALES.map((code) => [code, site + localizePath('/', code)]), ['x-default', `${site}/`]],
    `sitemap alternates for ${locale}`,
  );
}
for (const loc of sitemapLocs) {
  assert.ok(loc.startsWith(`${site}/`), `sitemap canonical host ${loc}`);
  assert.ok(localFor(loc), `sitemap local target ${loc}`);
  assert.doesNotMatch(
    loc,
    /newsletter|book|confirm|unsubscribe|404/,
    `sitemap excludes private page ${loc}`,
  );
}

// Manifest and icons stay consistent with the homepage.
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'site.webmanifest'), 'utf8'));
const home = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
assert.equal(manifest.name, 'Epsilon Chess');
assert.equal(manifest.short_name, 'Epsilon Chess');
assert.equal(manifest.start_url, '/');
assert.equal(manifest.scope, '/');
assert.equal(manifest.display, 'standalone');
assert.equal(
  manifest.theme_color,
  home.match(/<meta name="theme-color" content="([^"]+)">/)?.[1],
  'manifest theme-color',
);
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
for (const locale of ['nl', 'de'])
  for (const text of [llms, llmsFull])
    assert.ok(text.includes(`${site}/${locale}/`), `llms ${locale} home`);
assert.ok(llms.includes('https://play.epsilonchess.org'), 'llms online play');
assert.ok(llmsFull.includes('2,615–2,686'), 'llms-full strength uncertainty');
assert.ok(llmsFull.includes('Roadmap'), 'llms-full roadmap');

console.log(
  `SEO checks passed: ${htmlFiles.length} pages, ${sitemapLocs.length} sitemap URLs, ${headerBlocks.length} header rules.`,
);
