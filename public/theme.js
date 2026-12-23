(() => {
  const r = document.documentElement;
  let t = 'system';
  try {
    t = localStorage.getItem('epsilon-theme') || 'system';
  } catch {
    // Storage may be blocked.
  }
  r.dataset.theme = t;
})();
