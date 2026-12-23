// Writes the Dutch and German pages, the browser strings and the sitemap from the English pages
// in public/ and the catalogs in netlify/i18n/.
//   node scripts/build-locales.mjs           write the files
//   node scripts/build-locales.mjs --check   fail if a committed file is out of date
//   node scripts/build-locales.mjs --missing list English text that has no catalog entry
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  LOCALES,
  DEFAULT_LOCALE,
  catalogs,
  format,
  localizePath,
  t,
} from '../netlify/lib/i18n.mjs';

const root = fileURLToPath(new URL('../public/', import.meta.url));
export const SITE = 'https://epsilonchess.org';
export const TRANSLATED = LOCALES.filter((locale) => locale !== DEFAULT_LOCALE);
// Developer reference rendered from the English OpenAPI contract. It has no translated copies.
export const ENGLISH_ONLY = new Set(['api-docs/index.html']);
const OG_LOCALE = { en: 'en_US', nl: 'nl_NL', de: 'de_DE' };
const VOID = new Set(['meta', 'link', 'img', 'input', 'br']);
const VERSION = /\bv\d+\.\d+\.\d+\b/;

// Names, labels and values that are the same in every language.
const VERBATIM = new Set([
  'Epsilon Chess',
  'ΕEpsilon Chess',
  '← Epsilon Chess',
  'Epsilon Engine',
  'Epsilon Records',
  'Epsilon Lab',
  'Chess Made Simple',
  'Chess Made Simple · Epsilon Chess',
  'Epsilon Engine · {version}',
  'GitHub',
  'Rust',
  'MACOS',
  'WEB',
  'Mac',
  'Ask the GM',
  'Computer vs Computer',
  'nate@epsilonchess.org',
  'CLASSIC 2D · 3D',
  '© 2026 Epsilon Records',
  'Play. Understand. Evolve.',
  'Made with ❤️ by Epsilon',
]);
const LABEL = /^(?:ROADMAP \/|STOCKFISH UCI_ELO) \d+$/;

export function englishPages(directory = root) {
  const pages = [];
  (function walk(relative) {
    for (const entry of fs.readdirSync(path.join(directory, relative), { withFileTypes: true })) {
      const file = relative + entry.name;
      if (entry.isDirectory()) {
        if (relative || !TRANSLATED.includes(entry.name)) walk(file + '/');
      } else if (file.endsWith('.html')) pages.push(file);
    }
  })('');
  return pages.sort();
}

const routeOf = (file) => '/' + file.replace(/index\.html$/, '');

// Just enough HTML for our own well-formed pages. Nodes keep source offsets so untouched bytes survive.
function parse(html) {
  const top = { name: '#root', children: [], attrs: '', innerStart: 0 };
  const stack = [top];
  const token =
    /<!--[\s\S]*?-->|<!doctype[^>]*>|<(script|style|svg|pre)\b[\s\S]*?<\/\1>|<(\/?)([a-z][a-z\d]*)([^>]*)>|[^<]+/gi;
  for (const match of html.matchAll(token)) {
    const [raw, opaque, close, name, attrs] = match;
    const start = match.index,
      end = start + raw.length,
      parent = stack.at(-1);
    if (raw.startsWith('<!') || opaque) continue;
    if (!name) {
      parent.children.push({ name: '#text', text: raw, start, end });
      continue;
    }
    if (close) {
      if (parent.name !== name) throw new Error(`Unexpected </${name}> inside <${parent.name}>`);
      Object.assign(parent, { innerEnd: start, end });
      stack.pop();
      continue;
    }
    const node = { name, attrs, children: [], start, innerStart: end, innerEnd: end, end };
    parent.children.push(node);
    if (!VOID.has(name)) stack.push(node);
  }
  if (stack.length !== 1) throw new Error(`Unclosed <${stack.at(-1).name}>`);
  return top;
}

const attribute = (attrs, name) => new RegExp(`\\s${name}="([^"]*)"`).exec(attrs)?.[1];
const tags = (html) => html.match(/<[^>]+>/g) ?? [];
// Attributes stay in the page. Catalog messages contain bare tags only.
const bare = (html) => html.replace(/<(\/?[a-z][a-z\d]*)[^>]*>/gi, '<$1>');
const plain = (html) => bare(html).replace(/<[^>]+>/g, '');
const normalize = (text) => text.replace(VERSION, '{version}');

const english = new Map();
for (const [key, message] of Object.entries(catalogs.en.site)) {
  const text = format(message, 'en');
  if (english.has(text)) throw new Error(`Duplicate English text: ${key} and ${english.get(text)}`);
  english.set(text, key);
}

function translator(locale, used, missing) {
  return (source) => {
    const text = normalize(source);
    if (!/\p{L}/u.test(text) || VERBATIM.has(plain(text)) || LABEL.test(text)) return null;
    const key = english.get(text);
    if (!key) {
      missing.add(text);
      return null;
    }
    used.add(key);
    return t(locale, 'site', key, { version: VERSION.exec(source)?.[0] });
  };
}

// Put the page's attributes back on the translated tags, matching by tag name and order.
function restoreTags(message, source, where) {
  const originals = tags(source);
  const result = message.replace(/<[^>]+>/g, (tag) => {
    const index = originals.findIndex((original) => bare(original) === tag);
    if (index < 0) throw new Error(`${where}: unexpected ${tag} in "${message}"`);
    return originals.splice(index, 1)[0];
  });
  if (originals.length) throw new Error(`${where}: missing ${originals.join(' ')} in "${message}"`);
  return result;
}

function translatePage(file, html, locale, routes, used, missing) {
  const route = routeOf(file);
  const translate = translator(locale, used, missing);
  const legal = html.includes(' data-legal>');
  const edits = [];
  const edit = (start, end, text) => edits.push({ start, end, text });
  const escape = (text) => text.replace(/&(?!#?\w+;)/g, '&amp;').replace(/"/g, '&quot;');

  // Links between localized pages stay in the language. The selector, assets and API routes do not change.
  const localizeTag = (tag) => {
    if (/\shreflang="/.test(tag)) return tag;
    return tag
      .replace(/\s(href)="(\/[^"#]*)(#[^"]*)?"/, (whole, name, target, hash = '') =>
        routes.has(target) ? ` ${name}="${localizePath(target, locale)}${hash}"` : whole,
      )
      .replace(/\s(alt|aria-label)="([^"]*)"/g, (whole, name, value) => {
        const translated = translate(value);
        return translated === null ? whole : ` ${name}="${escape(translated)}"`;
      });
  };

  (function visit(node) {
    if (node.name === '#text') return;
    const open = html.slice(node.start, node.innerStart);
    if (node.name === 'meta') {
      const name = attribute(node.attrs, 'name') ?? attribute(node.attrs, 'property') ?? '';
      if (
        /^(?:description|og:(?:title|description|image:alt)|twitter:(?:title|description|image:alt))$/.test(
          name,
        )
      ) {
        const translated = translate(attribute(node.attrs, 'content'));
        if (translated !== null)
          edit(
            node.start,
            node.end,
            open.replace(/content="[^"]*"/, () => `content="${escape(translated)}"`),
          );
      }
      return;
    }
    if (/\sdata-legal/.test(node.attrs)) {
      // Legal text is published only in the language it was reviewed in.
      edit(
        node.start,
        node.innerStart,
        `<p class="legal-notice" role="note">${t(locale, 'legal', 'notice')}</p>` +
          open.replace(' data-legal', ' data-legal lang="en"'),
      );
      return;
    }
    if (node.name !== '#root') {
      const localized = localizeTag(open);
      if (/\shreflang="/.test(open)) return;
      const hasText = node.children.some(
        (child) => child.name === '#text' && /\p{L}/u.test(child.text),
      );
      if (hasText) {
        const source = html.slice(node.innerStart, node.innerEnd);
        const inner = source.replace(/<[a-z][^>]*>/gi, localizeTag);
        const translated = translate(bare(source));
        edit(
          node.start,
          node.innerEnd,
          localized +
            (translated === null ? inner : restoreTags(translated, inner, `${file} (${locale})`)),
        );
        return;
      }
      if (localized !== open) edit(node.start, node.innerStart, localized);
    }
    for (const child of node.children) visit(child);
  })(parse(html));

  let output = '',
    at = 0;
  for (const { start, end, text } of edits.sort((a, b) => a.start - b.start)) {
    output += html.slice(at, start) + text;
    at = end;
  }
  output += html.slice(at);

  const url = SITE + localizePath(route, locale);
  output = output
    .replace(
      /<!doctype html>/,
      `$&<!-- Generated from public/${file} by scripts/build-locales.mjs. Do not edit. -->`,
    )
    .replace(/<html lang="en"(?: data-negotiate)?/, `<html lang="${locale}"`)
    .replace(
      `<link rel="canonical" href="${SITE}${route}">`,
      `<link rel="canonical" href="${url}">`,
    )
    .replace(
      `<meta property="og:url" content="${SITE}${route}">`,
      `<meta property="og:url" content="${url}">`,
    )
    .replace(
      /<meta property="og:locale" content="en_US">(?:<meta property="og:locale:alternate"[^>]*>)+/,
      [
        `<meta property="og:locale" content="${OG_LOCALE[locale]}">`,
        ...LOCALES.filter((other) => other !== locale).map(
          (other) => `<meta property="og:locale:alternate" content="${OG_LOCALE[other]}">`,
        ),
      ].join(''),
    )
    .replaceAll(
      '<input type="hidden" name="locale" value="en">',
      `<input type="hidden" name="locale" value="${locale}">`,
    )
    .replace(' lang="en" aria-current="true">', ' lang="en">')
    .replace(
      ` hreflang="${locale}" lang="${locale}">`,
      ` hreflang="${locale}" lang="${locale}" aria-current="true">`,
    )
    .replace(
      /(<script type="application\/ld\+json">)([\s\S]*?)(<\/script>)/,
      (_, open, json, close) =>
        open +
        JSON.stringify(localizeData(JSON.parse(json), locale, url, route, translate, legal)) +
        close,
    );
  // English text under a Dutch or German URL is not a translation, so keep it out of search.
  if (legal)
    output = output.replace(/<link rel="canonical"/, '<meta name="robots" content="noindex">\n$&');
  return output;
}

function localizeData(data, locale, url, route, translate, legal) {
  for (const node of data['@graph']) {
    const text = (object, key) => {
      object[key] = translate(object[key]) ?? object[key];
    };
    if (node.description) text(node, 'description');
    if (['WebSite', 'WebPage', 'BreadcrumbList'].includes(node['@type'])) {
      node['@id'] = node['@id'].replace(SITE + route, () => url);
      if (node.url) node.url = url;
      if (node.isPartOf) node.isPartOf['@id'] = `${SITE}${localizePath('/', locale)}#website`;
      if (node.inLanguage && !legal) node.inLanguage = locale;
    }
    for (const item of node.itemListElement ?? []) {
      text(item, 'name');
      item.item = item.item.replace(SITE, () => SITE + '/' + locale);
    }
  }
  return data;
}

function sitemap(pages) {
  const alternates = (route) =>
    [...LOCALES.map((locale) => [locale, locale]), ['x-default', DEFAULT_LOCALE]]
      .map(
        ([name, locale]) =>
          `\n    <xhtml:link rel="alternate" hreflang="${name}" href="${SITE}${localizePath(route, locale)}"/>`,
      )
      .join('');
  const entries = pages.flatMap(([file, html]) => {
    if (html.includes('<meta name="robots" content="noindex">')) return [];
    const route = routeOf(file);
    if (ENGLISH_ONLY.has(file) || html.includes(' data-legal>'))
      return [`  <url><loc>${SITE}${route}</loc></url>`];
    return LOCALES.map(
      (locale) =>
        `  <url>\n    <loc>${SITE}${localizePath(route, locale)}</loc>${alternates(route)}\n  </url>`,
    );
  });
  return `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">
${entries.join('\n')}
</urlset>
`;
}

function browserMessages() {
  const messages = Object.fromEntries(
    LOCALES.map((locale) => [
      locale,
      Object.fromEntries(
        Object.keys(catalogs.en.browser).map((key) => [key, t(locale, 'browser', key)]),
      ),
    ]),
  );
  return `// Generated from netlify/i18n/ by scripts/build-locales.mjs. Do not edit.
window.epsilonText = (messages => key => (messages[document.documentElement.lang] ?? messages.en)[key])(${JSON.stringify(messages, null, 1)});
`;
}

// Returns every generated file, plus catalog problems for the checks.
export function build() {
  const pages = englishPages().map((file) => [
    file,
    fs.readFileSync(path.join(root, file), 'utf8'),
  ]);
  const localized = pages.filter(([file]) => !ENGLISH_ONLY.has(file));
  const routes = new Set(localized.map(([file]) => routeOf(file)));
  const used = new Set(),
    missing = new Set(),
    files = new Map();
  for (const locale of TRANSLATED) {
    for (const [file, html] of localized)
      files.set(`${locale}/${file}`, translatePage(file, html, locale, routes, used, missing));
  }
  files.set('messages.js', browserMessages());
  files.set('sitemap.xml', sitemap(pages));
  return {
    files,
    missing: [...missing],
    unused: Object.keys(catalogs.en.site).filter((key) => !used.has(key)),
  };
}

export function staleFiles(files) {
  const stale = [...files]
    .filter(([file, text]) => {
      const target = path.join(root, file);
      return !fs.existsSync(target) || fs.readFileSync(target, 'utf8') !== text;
    })
    .map(([file]) => file);
  for (const locale of TRANSLATED) {
    if (!fs.existsSync(path.join(root, locale))) continue;
    for (const file of fs.readdirSync(path.join(root, locale), {
      recursive: true,
      withFileTypes: true,
    })) {
      const relative = path.relative(root, path.join(file.parentPath, file.name));
      if (file.isFile() && !files.has(relative)) stale.push(`${relative} (no English page)`);
    }
  }
  return stale;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { files, missing, unused } = build();
  if (process.argv.includes('--missing')) {
    console.log(JSON.stringify(missing, null, 1));
  } else if (missing.length || unused.length) {
    console.error(
      [
        ...missing.map((text) => `No catalog entry for: ${text}`),
        ...unused.map((key) => `Unused catalog entry: ${key}`),
      ].join('\n'),
    );
    process.exitCode = 1;
  } else if (process.argv.includes('--check')) {
    const stale = staleFiles(files);
    if (stale.length) {
      console.error(`Run node scripts/build-locales.mjs. Out of date: ${stale.join(', ')}`);
      process.exitCode = 1;
    } else console.log(`Locale files are current: ${files.size}.`);
  } else {
    for (const [file, text] of files) {
      fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
      fs.writeFileSync(path.join(root, file), text);
    }
    console.log(`Wrote ${files.size} locale files.`);
  }
}
