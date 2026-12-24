// Language choice. Runs in <head> so a first visit can move to its language before the page paints.
// Order: URL prefix, account preference, saved choice, browser languages, English.
(() => {
  const LOCALES = ['en', 'nl', 'de'];
  const NAME = 'eps_lang';
  // Same-origin route to https://epsilonkit.id/api/v1/me/preferences.
  const ACCOUNT = '/api/v1/me/preferences';
  const root = document.documentElement;
  const match = (tag) => {
    const base = String(tag ?? '')
      .toLowerCase()
      .split('-')[0];
    return LOCALES.includes(base) ? base : null;
  };
  // Storage can be blocked. Every read and write is optional.
  const read = (store, key) => {
    try {
      return window[store].getItem(key);
    } catch {
      return null;
    }
  };
  const write = (store, key, value) => {
    try {
      if (value === null) window[store].removeItem(key);
      else window[store].setItem(key, value);
    } catch {
      // Storage may be blocked.
    }
  };
  const saved = () => {
    let cookie;
    try {
      cookie = document.cookie
        .split('; ')
        .find((part) => part.startsWith(NAME + '='))
        ?.slice(NAME.length + 1);
    } catch {
      // Storage may be blocked.
    }
    return match(cookie) ?? match(read('localStorage', NAME));
  };
  const save = (language) => {
    write('localStorage', NAME, language);
    try {
      document.cookie =
        `${NAME}=${language}; Path=/; Max-Age=31536000; SameSite=Lax` +
        (location.protocol === 'https:' ? '; Secure' : '');
    } catch {
      // Storage may be blocked.
    }
  };
  // Only the English entry pages move visitors. A prefixed URL is already an explicit choice,
  // and pages opened from an email stay put.
  const enter = (language) => {
    if (!root.hasAttribute('data-negotiate') || !language || language === 'en') return;
    location.replace('/' + language + location.pathname + location.search + location.hash);
  };

  let chosen = false;
  document.addEventListener('click', (event) => {
    const link = event.target.closest?.('.language a[hreflang]');
    const language = match(link?.hreflang);
    if (!language) return;
    chosen = true;
    save(language);
    // The next page tells the account, so navigation never waits for the network. A signed-out
    // choice stays in this browser and never replaces the preference of whoever signs in later.
    if (read('localStorage', 'eps_lang_account') === '1')
      write('sessionStorage', 'eps_lang_pending', language);
    // Keep the current section, or the emailed token this page has already taken from its address.
    link.hash = window.emailFragment || location.hash;
  });

  // Signed out: forget the account, keep the local choice.
  const disconnect = () => {
    write('localStorage', 'eps_lang_account', null);
    write('sessionStorage', 'eps_lang_pending', null);
    write('sessionStorage', 'eps_lang_read', null);
  };
  const account = async (token, language) => {
    const response = await fetch(ACCOUNT, {
      method: language ? 'PUT' : 'GET',
      credentials: 'omit',
      cache: 'no-store',
      signal: AbortSignal.timeout(5000),
      headers: {
        authorization: 'Bearer ' + token,
        ...(language && { 'content-type': 'application/json' }),
      },
      ...(language && { body: JSON.stringify({ language }) }),
    });
    if (response.status === 401) disconnect();
    return { status: response.status, preference: response.ok ? await response.json() : null };
  };
  // Sign-in code calls this on every page once its session is known. getToken returns a
  // Clerk session JWT, or null when signed out. Without a token nothing is requested.
  // Never pass an API key here: it would be exposed to the page.
  const connect = async (getToken) => {
    try {
      const token = await getToken();
      if (!token) return disconnect();
      write('localStorage', 'eps_lang_account', '1');
      const pending = match(read('sessionStorage', 'eps_lang_pending'));
      if (pending) {
        const { status } = await account(token, pending);
        // Keep the choice for the next page after an outage, unless a newer one replaced it.
        if (
          status < 500 &&
          status !== 429 &&
          read('sessionStorage', 'eps_lang_pending') === pending
        )
          write('sessionStorage', 'eps_lang_pending', null);
        return;
      }
      if (read('sessionStorage', 'eps_lang_read')) return;
      const { preference } = await account(token);
      if (!preference) return;
      write('sessionStorage', 'eps_lang_read', '1');
      const language = preference.isDefault ? null : match(preference.language);
      if (!language || chosen) return;
      save(language);
      enter(language);
    } catch {
      // Offline, blocked or timed out: the local choice stands.
    }
  };
  window.epsilonLanguage = { connect };

  enter(saved() ?? (navigator.languages ?? [navigator.language]).map(match).find(Boolean));
})();
