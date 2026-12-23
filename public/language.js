// Language choice. Runs in <head> so a first visit can move to its language before the page paints.
// Order: URL prefix, account preference, saved choice, browser languages, English.
(() => {
  const LOCALES = ['en', 'nl', 'de'];
  const NAME = 'eps_lang';
  const ACCOUNT = 'https://epsilonkit.id/api/me/preferences';
  const root = document.documentElement;
  const match = tag => {
    const base = String(tag ?? '').toLowerCase().split('-')[0];
    return LOCALES.includes(base) ? base : null;
  };
  // Storage can be blocked. Every read and write is optional.
  const read = (store, key) => { try { return window[store].getItem(key); } catch { return null; } };
  const write = (store, key, value) => {
    try { value === null ? window[store].removeItem(key) : window[store].setItem(key, value); } catch {}
  };
  const saved = () => {
    let cookie;
    try { cookie = document.cookie.split('; ').find(part => part.startsWith(NAME + '='))?.slice(NAME.length + 1); } catch {}
    return match(cookie) ?? match(read('localStorage', NAME));
  };
  const save = language => {
    write('localStorage', NAME, language);
    try {
      document.cookie = `${NAME}=${language}; Path=/; Max-Age=31536000; SameSite=Lax` + (location.protocol === 'https:' ? '; Secure' : '');
    } catch {}
  };
  // Only the English entry pages move visitors. A prefixed URL is already an explicit choice,
  // and pages opened from an email stay put.
  const enter = language => {
    if (!root.hasAttribute('data-negotiate') || !language || language === 'en') return;
    location.replace('/' + language + location.pathname + location.search + location.hash);
  };

  let chosen = false;
  document.addEventListener('click', event => {
    const link = event.target.closest?.('.language a[hreflang]');
    const language = match(link?.hreflang);
    if (!language) return;
    chosen = true;
    save(language);
    // The next page tells the account, so navigation never waits for the network.
    write('sessionStorage', 'eps_lang_pending', language);
    // Keep the current section, or the emailed token this page has already taken from its address.
    link.hash = window.emailFragment || location.hash;
  });

  // Signed-out, blocked and offline requests all resolve to null and change nothing.
  const account = async (method, language) => {
    try {
      const response = await fetch(ACCOUNT, {
        method, credentials: 'include', cache: 'no-store', signal: AbortSignal.timeout(4000),
        ...(language && { headers: { 'content-type': 'application/json' }, body: JSON.stringify({ language }) }),
      });
      return response.ok ? await response.json() : null;
    } catch { return null; }
  };
  const sync = async () => {
    const pending = match(read('sessionStorage', 'eps_lang_pending'));
    if (pending) {
      write('sessionStorage', 'eps_lang_pending', null);
      write('localStorage', 'eps_lang_account', await account('PUT', pending) ? '1' : null);
      return;
    }
    // This site has no sign-in. Read the account only where saving to it has worked, once per tab.
    if (read('localStorage', 'eps_lang_account') !== '1' || read('sessionStorage', 'eps_lang_read')) return;
    write('sessionStorage', 'eps_lang_read', '1');
    const preference = await account('GET');
    const language = preference?.isDefault ? null : match(preference?.language);
    if (!language || chosen) return;
    save(language);
    enter(language);
  };

  enter(saved() ?? (navigator.languages ?? [navigator.language]).map(match).find(Boolean));
  sync();
})();
