(() => {
  const r = document.documentElement;
  let t = 'system';
  try {
    t = localStorage.getItem('epsilon-theme') || 'system';
  } catch {}
  r.dataset.theme = t;
})();
