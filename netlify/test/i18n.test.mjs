import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { LOCALES, acceptLanguage, catalogs, format, localizePath, matchLocale, requestLocale, t } from '../lib/i18n.mjs';
import { bookEmail, confirmationEmail } from '../lib/book-email.mjs';
import * as newsletter from '../lib/newsletter-email.mjs';
import { build, staleFiles } from '../../scripts/build-locales.mjs';

const flat = (catalog) => Object.entries(catalog).flatMap(([section, messages]) =>
  Object.entries(messages).map(([key, message]) => [`${section}.${key}`, message]));
const publicFile = (file) => readFileSync(new URL('../../public/' + file, import.meta.url), 'utf8');

test('every catalog has the same keys, tags and parameters, and keeps brand names', () => {
  const english = new Map(flat(catalogs.en));
  const parts = (message, pattern) => (message.match(pattern) ?? []).sort();
  const brands = /Epsilon Chess|Epsilon Engine|Epsilon Records|Chess Made Simple|Quiet Files|Stockfish|Nate Houk|GM Commentary|Ask the GM|Game Analysis|Engine Reasoning/g;
  for (const locale of ['nl', 'de']) {
    const entries = flat(catalogs[locale]);
    assert.deepEqual(entries.map(([key]) => key), [...english.keys()], locale);
    for (const [key, message] of entries) {
      const source = english.get(key);
      assert.ok(message.trim(), `${locale} ${key}`);
      for (const pattern of [/<[^>]+>/g, /\{\w+\}/g]) assert.deepEqual(parts(message, pattern), parts(source, pattern), `${locale} ${key}`);
      for (const brand of new Set(source.match(brands))) assert.ok(message.includes(brand), `${locale} ${key}: ${brand}`);
    }
  }
});

test('missing translations fall back to English and unknown keys fail', () => {
  const saved = catalogs.nl.api.limited;
  try {
    delete catalogs.nl.api.limited;
    assert.equal(t('nl', 'api', 'limited'), catalogs.en.api.limited);
  } finally { catalogs.nl.api.limited = saved; }
  assert.equal(t('fr', 'api', 'limited'), catalogs.en.api.limited);
  assert.throws(() => t('nl', 'api', 'nope'), /Unknown message/);
});

test('numbers, dates and units follow the locale', () => {
  const message = '{number:2650} {percent:9.25} {date:2026-12-17} {hours:12} {megabytes:50} {name}';
  const clean = (locale) => format(message, locale, { name: '$&' }).replace(/\s/g, ' ');
  assert.equal(clean('en'), '2,650 9.25% 17 December 2026 12 hours 50 MB $&');
  assert.equal(clean('nl'), '2.650 9,25% 17 december 2026 12 uur 50 MB $&');
  assert.equal(clean('de'), '2.650 9,25 % 17. Dezember 2026 12 Stunden 50 MB $&');
});

test('locale negotiation: form, cookie, Accept-Language, English', () => {
  for (const [tag, expected] of [['nl', 'nl'], ['nl-BE', 'nl'], ['DE-at', 'de'], ['fr', null], ['en_US', null], ['../de', null], ['', null], [null, null]]) {
    assert.equal(matchLocale(tag), expected, String(tag));
  }
  for (const [header, expected] of [['de;q=0.5, nl;q=0.9', 'nl'], ['fr, de-CH;q=0.8, en;q=0.7', 'de'], ['nl;q=0, de;q=0.1', 'de'], ['fr', null], ['*', 'en'], ['nl;q=x', null], [null, null]]) {
    assert.equal(acceptLanguage(header), expected, String(header));
  }
  const request = new Request('https://epsilonchess.org/', { headers: { cookie: 'a=1; eps_lang=de', 'accept-language': 'nl' } });
  assert.equal(requestLocale(request, new URLSearchParams('locale=nl')), 'nl');
  assert.equal(requestLocale(request, new URLSearchParams('locale=<script>')), 'de');
  assert.equal(requestLocale(new Request('https://epsilonchess.org/', { headers: { 'accept-language': 'nl' } })), 'nl');
  assert.equal(requestLocale(new Request('https://epsilonchess.org/')), 'en');
  assert.equal(localizePath('/book/', 'en'), '/book/');
  assert.equal(localizePath('/book/', 'de'), '/de/book/');
});

test('generated pages are complete and committed', () => {
  const { files, missing, unused } = build();
  assert.deepEqual({ missing, unused, stale: staleFiles(files) }, { missing: [], unused: [], stale: [] });
  for (const locale of ['nl', 'de']) {
    const home = files.get(`${locale}/index.html`);
    assert.ok(home.includes(`href="/${locale}/#book"`) === false && home.includes('href="#book"'), 'same-page anchors stay relative');
    assert.ok(home.includes(`href="/${locale}/privacy/"`));
    assert.ok(home.includes('action="/api/book-signup"') && home.includes('src="/images/macos-main.png"'));
    assert.ok(home.includes('<code>chmod +x epsilon-engine\n./epsilon-engine play</code>'), 'commands stay as typed');
    assert.ok(files.get(`${locale}/book/confirm/index.html`).includes(`href="/${locale}/#book-signup"`));
  }
});

const link = 'https://epsilonchess.org/x/#token', stop = 'https://epsilonchess.org/s/#token';
const emails = (locale) => [bookEmail(link, locale), confirmationEmail(link, locale),
  newsletter.confirmationEmail(link, stop, 'r@example.org', locale), newsletter.welcomeEmail(stop, 'r@example.org', locale)];

test('approved English emails have not changed', () => {
  const U = 'https://epsilonchess.org/';
  const hash = (message) => createHash('sha256').update(JSON.stringify(message)).digest('hex').slice(0, 16);
  assert.deepEqual([bookEmail(U + 'book/#k'), confirmationEmail(U + 'book/confirm/#t'),
    newsletter.confirmationEmail(U + 'c#t', U + 's#t', 'r@example.org'), newsletter.welcomeEmail(U + 's#t', 'r@example.org')].map(hash),
  ['85f2f31390e5f60b', '2d1223ee83264e64', '6175ec620f53c445', '882cfb200dcdec6b']);
});

test('translated emails keep the design, sender and links, and match the pages they mention', () => {
  const english = emails('en');
  const tags = (html) => html.replace(/lang="\w+"/, '').match(/<[^>]+>/g);
  for (const locale of ['nl', 'de']) {
    emails(locale).forEach((message, index) => {
      assert.equal(message.from, english[index].from);
      assert.equal(message.reply_to, english[index].reply_to);
      assert.notEqual(message.subject, english[index].subject);
      assert.ok(message.html.includes(`<html lang="${locale}">`));
      assert.deepEqual(tags(message.html), tags(english[index].html));
      assert.doesNotMatch(message.html + message.text, /undefined|\{\w+[:}]/);
    });
    const [book, confirm, newsConfirm, welcome] = emails(locale);
    const strip = (file) => publicFile(`${locale}/${file}/index.html`);
    assert.ok(strip('book/check-email').includes(`<strong>${confirm.subject}</strong>`));
    assert.ok(strip('newsletter/check-email').includes(`<strong>${newsConfirm.subject}</strong>`));
    assert.ok(strip('book/confirmed').includes(book.subject));
    assert.ok(strip('newsletter/confirmed').includes(welcome.subject));
    const button = t(locale, 'site', 'confirm.button');
    for (const text of [confirm.text, newsConfirm.text, strip('book/check-email'), strip('newsletter/check-email')]) assert.ok(text.includes(button));
    const reader = strip('book');
    for (const key of ['Read', 'Pdf', 'Epub', 'Html', 'Listen', 'Chapters']) assert.ok(reader.includes('>' + t(locale, 'email', 'button' + key)), key);
    assert.ok(t(locale, 'email', 'buttonMp3').includes(t(locale, 'site', 'reader.mp3')));
  }
});

// language.js runs unmodified against a small fake browser.
async function visit(url, { languages = ['en-US'], cookie = '', local = {}, session = {}, account, blocked = false, emailFragment } = {}) {
  const location = new URL(url);
  const page = { moved: null, cookies: [], requests: [], local, session };
  const locale = LOCALES.find((code) => location.pathname.startsWith(`/${code}/`)) ?? 'en';
  const storage = (data) => ({
    getItem: (key) => { if (blocked) throw new Error('blocked'); return data[key] ?? null; },
    setItem: (key, value) => { if (blocked) throw new Error('blocked'); data[key] = value; },
    removeItem: (key) => { delete data[key]; },
  });
  const window = { localStorage: storage(local), sessionStorage: storage(session), emailFragment };
  const negotiate = /<html[^>]* data-negotiate/.test(publicFile(location.pathname.slice(1) + 'index.html'));
  let click;
  vm.runInNewContext(publicFile('language.js'), {
    window, AbortSignal, navigator: { languages },
    location: { ...Object.fromEntries(['pathname', 'search', 'hash', 'protocol'].map((key) => [key, location[key]])), replace: (to) => { page.moved = to; } },
    document: {
      documentElement: { lang: locale, hasAttribute: () => negotiate },
      get cookie() { return cookie; }, set cookie(value) { page.cookies.push(value); },
      addEventListener: (_, listener) => { click = listener; },
    },
    fetch: async (target, options) => {
      page.requests.push([options.method, target, options.credentials, options.body]);
      if (!account) throw new TypeError('Failed to fetch');
      return account(options);
    },
  });
  page.choose = (language) => {
    const anchor = { hreflang: language, hash: '' };
    click({ target: { closest: () => anchor } });
    return anchor;
  };
  await new Promise((resolve) => setImmediate(resolve));
  return page;
}
const home = 'https://epsilonchess.org/';

test('first visits follow the browser language and keep the query and section', async () => {
  assert.equal((await visit(home + '?a=1#book', { languages: ['fr', 'nl-BE', 'en'] })).moved, '/nl/?a=1#book');
  assert.equal((await visit(home + 'newsletter/', { languages: ['de-AT'] })).moved, '/de/newsletter/');
  for (const languages of [['en-US', 'de'], ['fr'], []]) assert.equal((await visit(home, { languages })).moved, null);
});

test('URL prefix wins, then the saved choice, then the browser', async () => {
  assert.equal((await visit(home + 'nl/', { cookie: 'eps_lang=de', languages: ['de'] })).moved, null);
  assert.equal((await visit(home, { cookie: 'x=1; eps_lang=en', languages: ['nl'] })).moved, null);
  assert.equal((await visit(home, { cookie: 'eps_lang=de', local: { eps_lang: 'nl' } })).moved, '/de/');
  assert.equal((await visit(home, { local: { eps_lang: 'nl' } })).moved, '/nl/');
  assert.equal((await visit(home, { cookie: 'eps_lang=//evil.example', languages: ['nl'] })).moved, '/nl/');
});

test('pages opened from an email never move, so their token is not lost', async () => {
  for (const path of ['book/', 'book/confirm/', 'newsletter/confirm/', 'newsletter/unsubscribe/', 'privacy/']) {
    assert.equal((await visit(home + path + '#secret', { languages: ['nl'] })).moved, null, path);
  }
  const page = await visit(home + 'book/confirm/', { emailFragment: 'secret' });
  assert.equal(page.choose('nl').hash, 'secret');
});

test('choosing a language saves it and tells the account from the next page', async () => {
  const page = await visit(home + '#book');
  assert.deepEqual(page.requests, [], 'no account request without a choice');
  assert.equal(page.choose('de').hash, '#book');
  assert.deepEqual(page.cookies, ['eps_lang=de; Path=/; Max-Age=31536000; SameSite=Lax; Secure']);
  assert.equal(page.local.eps_lang, 'de');
  const { local, session } = page;
  const ok = (body) => async () => ({ ok: true, json: async () => body });
  const next = await visit(home + 'de/', { local, session, account: ok({ language: 'de', isDefault: false }) });
  assert.deepEqual(next.requests, [['PUT', 'https://epsilonkit.id/api/me/preferences', 'include', '{"language":"de"}']]);
  assert.equal(local.eps_lang_account, '1');

  // A later tab reads the account, whose newer choice beats the local one.
  const later = await visit(home, { cookie: 'eps_lang=en', local, session: {}, account: ok({ language: 'nl-BE', isDefault: false }) });
  assert.deepEqual(later.requests, [['GET', 'https://epsilonkit.id/api/me/preferences', 'include', undefined]]);
  assert.equal(local.eps_lang, 'nl');
  assert.equal(later.moved, '/nl/');
  const unset = await visit(home, { local: { eps_lang: 'en', eps_lang_account: '1' }, account: ok({ language: 'en', isDefault: true }) });
  assert.deepEqual([unset.moved, unset.cookies], [null, []]);
});

test('signed-out, offline and blocked browsers keep the local choice', async () => {
  for (const account of [undefined, async () => ({ ok: false, status: 401 }), async () => ({ ok: true, json: async () => { throw new Error('bad'); } })]) {
    const local = { eps_lang: 'nl' }, session = { eps_lang_pending: 'nl' };
    const page = await visit(home + 'nl/', { local, session, account });
    assert.equal(page.requests.length, 1);
    assert.deepEqual([local, session], [{ eps_lang: 'nl' }, {}], 'not retried and not marked as linked');
  }
  const blocked = await visit(home, { blocked: true, languages: ['nl'] });
  assert.equal(blocked.moved, '/nl/');
  blocked.choose('de');
  assert.equal(blocked.cookies.length, 1);
});

test('browser strings load in each language', () => {
  const messages = publicFile('messages.js');
  for (const locale of [...LOCALES, 'xx']) {
    const window = {};
    vm.runInNewContext(messages, { window, document: { documentElement: { lang: locale } } });
    assert.equal(window.epsilonText('appearance'), t(locale, 'browser', 'appearance'));
  }
});
