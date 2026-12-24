void (async () => {
  try {
    const response = await fetch('/api/v1/newsletter-status', {
      headers: { accept: 'application/json' },
      cache: 'no-store',
    });
    if (!response.ok) return;
    const status = await response.json();
    if (status?.open !== true) return;
    for (const element of document.querySelectorAll('[data-newsletter-only]'))
      element.hidden = false;
    for (const element of document.querySelectorAll('[data-newsletter-closed]'))
      element.hidden = true;
  } catch {
    // Leave the default, closed experience in place.
  }
})();
