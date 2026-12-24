const isToken = (value) => /^[\w-]{43}$/.test(value);
window.addEventListener('hashchange', () => {
  if (isToken(location.hash.slice(1))) location.reload();
});
void (async () => {
  const text = window.epsilonText;
  const id = (name) => document.getElementById(name);
  const fragment = window.emailFragment ?? location.hash.slice(1);
  if (fragment) history.replaceState(null, '', location.pathname);
  let token = isToken(fragment) ? fragment : '';
  try {
    token ||= sessionStorage.getItem('book-key');
  } catch {
    // Storage may be blocked.
  }
  if (!token || !isToken(token)) return;
  const message = id('message');
  try {
    const bytes = Uint8Array.from(
      atob(token.replaceAll('-', '+').replaceAll('_', '/') + '='),
      (c) => c.charCodeAt(0),
    );
    const key = await crypto.subtle.importKey('raw', bytes, 'AES-GCM', false, ['decrypt']);
    async function edition(ext, type) {
      const response = await fetch('/book/' + ext + '.bin?v=3', { cache: 'no-cache' });
      if (!response.ok) throw new Error('Edition unavailable');
      const data = new Uint8Array(await response.arrayBuffer());
      const file = await crypto.subtle.decrypt(
        {
          name: 'AES-GCM',
          iv: data.subarray(0, 12),
          additionalData: new TextEncoder().encode(ext),
        },
        key,
        data.subarray(12),
      );
      const link = id(ext);
      link.href = URL.createObjectURL(new Blob([file], { type }));
      link.download = 'Chess Made Simple.' + ext;
      link.hidden = false;
      return { url: link.href, file };
    }
    // The standalone download is fully self-contained. A blob: tab cannot resolve
    // relative URLs and the site's CSP blocks inline code, so the reader tab gets
    // same-origin copies of the edition stylesheet and script injected here.
    function forReaderTab(file) {
      const head =
        `<link rel="stylesheet" href="${location.origin}/book/edition.css">` +
        `<script defer src="${location.origin}/book/edition.js"></script>`;
      const html = new TextDecoder().decode(file);
      return new TextEncoder().encode(
        html.includes('<head>') ? html.replace('<head>', '<head>' + head) : head + html,
      );
    }
    const [{ file: htmlFile }] = await Promise.all([
      edition('html', 'text/html'),
      edition('epub', 'application/epub+zip'),
      edition('pdf', 'application/pdf'),
    ]);
    id('read').href = URL.createObjectURL(
      new Blob([forReaderTab(htmlFile)], { type: 'text/html' }),
    );
    try {
      sessionStorage.setItem('book-key', token);
    } catch {
      // Storage may be blocked.
    }
    message.hidden = true;
    id('editions').hidden = false;
    const chapters = id('chapters');
    chapters.onclick = async () => {
      chapters.disabled = true;
      chapters.textContent = text('loadingChapters');
      try {
        await edition('zip', 'application/zip');
        chapters.hidden = true;
        id('zip').focus();
      } catch {
        chapters.disabled = false;
        chapters.textContent = text('retryChapters');
      }
    };
    const listen = id('listen');
    listen.onclick = async () => {
      listen.disabled = true;
      listen.textContent = text('loading');
      try {
        const audio = document.querySelector('audio');
        audio.src = (await edition('mp3', 'audio/mpeg')).url;
        audio.hidden = false;
        listen.hidden = true;
      } catch {
        listen.disabled = false;
        listen.textContent = text('retryAudio');
      }
    };
  } catch {
    message.prepend(text('unlockFailed'));
  }
})();
