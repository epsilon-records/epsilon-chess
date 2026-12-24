document.addEventListener('DOMContentLoaded', () => {
  const b = document.querySelector('.nav-toggle'),
    n = document.querySelector('.nav-links');
  if (b && n) {
    b.addEventListener('click', () => {
      const o = b.getAttribute('aria-expanded') !== 'true';
      b.setAttribute('aria-expanded', String(o));
      n.classList.toggle('is-open', o);
    });
    n.querySelectorAll('a').forEach((a) =>
      a.addEventListener('click', () => {
        b.setAttribute('aria-expanded', 'false');
        n.classList.remove('is-open');
      }),
    );
  }
  const f = document.querySelector('[data-theme-switch]');
  if (f) {
    const s = document.createElement('fieldset');
    s.className = 'theme-switch';
    const t = window.epsilonText;
    s.innerHTML =
      '<legend>' +
      t('appearance') +
      '</legend><label><input type="radio" name="theme" value="system"> ' +
      t('system') +
      '</label><label><input type="radio" name="theme" value="light"> ' +
      t('light') +
      '</label><label><input type="radio" name="theme" value="dark"> ' +
      t('dark') +
      '</label>';
    f.append(s);
    s.querySelectorAll('input').forEach((i) => {
      i.checked = i.value === (document.documentElement.dataset.theme || 'system');
      i.addEventListener('change', () => {
        document.documentElement.dataset.theme = i.value;
        try {
          localStorage.setItem('epsilon-theme', i.value);
        } catch {
          // Storage may be blocked.
        }
      });
    });
  }
});
