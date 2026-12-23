// Shared by the site generator, the functions and the email templates.
// Locale rules follow the central contract in epsilonkit-id docs/i18n.md.
import en from '../i18n/en.mjs';
import nl from '../i18n/nl.mjs';
import de from '../i18n/de.mjs';

export const DEFAULT_LOCALE = 'en';
export const LOCALES = ['en', 'nl', 'de'];
export const COOKIE = 'eps_lang';
export const catalogs = { en, nl, de };
// en-GB matches the site's existing English dates ("17 December 2026").
const INTL = { en: 'en-GB', nl: 'nl-NL', de: 'de-DE' };

// 'nl-BE' resolves to 'nl'. Anything malformed or unsupported resolves to null.
export function matchLocale(tag) {
  if (typeof tag !== 'string') return null;
  const base = /^([a-z]{2,3})(?:-[a-z\d]{2,8}){0,3}$/i.exec(tag.trim())?.[1].toLowerCase();
  return LOCALES.includes(base) ? base : null;
}

export function acceptLanguage(header) {
  return (
    (header ?? '')
      .split(',')
      .map((entry) => {
        const [tag, ...params] = entry.split(';').map((part) => part.trim());
        const q = params.find((param) => /^q=/i.test(param));
        return { tag, q: q ? Number(q.slice(2)) : 1 };
      })
      .filter(({ q }) => q > 0 && q <= 1)
      .sort((a, b) => b.q - a.q)
      .map(({ tag }) => (tag === '*' ? DEFAULT_LOCALE : matchLocale(tag)))
      .find(Boolean) ?? null
  );
}

function cookieLocale(header) {
  const value = (header ?? '')
    .split(';')
    .map((part) => part.trim())
    .find((part) => part.startsWith(COOKIE + '='));
  return value ? matchLocale(value.slice(COOKIE.length + 1)) : null;
}

// The submitted page's own language wins, then the saved choice, then the browser.
export function requestLocale(request, fields) {
  return (
    matchLocale(fields?.get('locale')) ??
    cookieLocale(request.headers.get('cookie')) ??
    acceptLanguage(request.headers.get('accept-language')) ??
    DEFAULT_LOCALE
  );
}

// English is unprefixed. `path` is always the English path.
export const localizePath = (path, locale) =>
  locale === DEFAULT_LOCALE ? path : '/' + locale + path;

const formatters = {
  number: (value, locale) => new Intl.NumberFormat(locale).format(value),
  percent: (value, locale) =>
    new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 }).format(
      value / 100,
    ),
  date: (value, locale) =>
    new Intl.DateTimeFormat(locale, { dateStyle: 'long', timeZone: 'UTC' }).format(new Date(value)),
  hours: (value, locale) =>
    new Intl.NumberFormat(locale, { style: 'unit', unit: 'hour', unitDisplay: 'long' }).format(
      value,
    ),
  megabytes: (value, locale) =>
    new Intl.NumberFormat(locale, { style: 'unit', unit: 'megabyte' }).format(value),
};

// Fills {name} from params, and {number:2650}, {date:2026-12-17} etc. through Intl.
export function format(message, locale, params = {}) {
  return message.replace(/\{(\w+)(?::([^{}]+))?\}/g, (token, name, value) => {
    if (value !== undefined && formatters[name])
      return formatters[name](name === 'date' ? value : Number(value), INTL[locale]);
    return Object.hasOwn(params, name) ? params[name] : token;
  });
}

// A missing translation falls back to English. A key missing from English is a bug.
export function t(locale, section, key, params) {
  const translated = catalogs[locale]?.[section]?.[key];
  const message = translated ?? catalogs[DEFAULT_LOCALE][section]?.[key];
  if (message === undefined) throw new Error(`Unknown message ${section}.${key}`);
  return format(message, translated === undefined ? DEFAULT_LOCALE : locale, params);
}
