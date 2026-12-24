// API reference and request sender. Everything from the contract, the person or a server is
// written with textContent or value, so it cannot become markup.
(() => {
  'use strict';
  const STORAGE_KEY = 'epsilon-api-docs-key';
  const TIMEOUT_MS = 60_000;
  const MAX_SHOWN = 200_000;
  const ACCESS_ERRORS = {
    401: 'The key is missing or wrong. Enter a key this server accepts, then send again.',
    402: 'The server requires payment or more credit before it accepts this request.',
    403: 'The server understood the request but does not allow it. Check what this key may do.',
    429: 'The server is busy or a rate limit was reached. Wait a moment, then send again.',
  };

  const id = (name) => document.getElementById(name);
  const el = (tag, props = {}, ...children) => {
    const node = Object.assign(document.createElement(tag), props);
    node.append(...children);
    return node;
  };
  const baseInput = id('base-url');
  const keyInput = id('api-key');
  const remember = id('key-remember');

  // The key exists only here, in the Authorization header and, if chosen, in session storage.
  // It is tied to the server it was entered for, so a new base URL never receives it.
  let key = '';
  let keyBase = '';

  function readBase() {
    let url;
    try {
      url = new URL(baseInput.value.trim());
    } catch {
      throw new Error('Enter a full URL such as http://127.0.0.1:8787.');
    }
    const loopback = ['127.0.0.1', 'localhost'].includes(url.hostname);
    if (url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback)) {
      throw new Error('Use https, or http for 127.0.0.1 and localhost.');
    }
    if (url.username || url.password || url.search || url.hash) {
      throw new Error('Remove the username, password, query or fragment from the base URL.');
    }
    return url.origin + url.pathname.replace(/\/+$/, '');
  }

  function saveSession() {
    try {
      if (key && remember.checked)
        sessionStorage.setItem(STORAGE_KEY, JSON.stringify({ key, base: keyBase }));
      else sessionStorage.removeItem(STORAGE_KEY);
      return true;
    } catch {
      remember.checked = false;
      return false;
    }
  }

  function showKey(message) {
    keyInput.value = '';
    id('key-save').textContent = key ? 'Replace key' : 'Use key';
    id('key-clear').disabled = !key;
    id('key-status').textContent = message;
  }

  function clearKey(message) {
    key = '';
    keyBase = '';
    saveSession();
    showKey(message);
  }

  function keyMessage() {
    return `Key set for ${keyBase}. ${remember.checked ? 'Kept in this tab’s session storage.' : 'Kept in memory only.'}`;
  }

  function useKey() {
    const entered = keyInput.value.trim();
    keyInput.value = '';
    if (!entered) {
      id('key-status').textContent = key
        ? 'Enter a new key to replace the current one.'
        : 'Enter a key first.';
      return false;
    }
    if (!/^[\x21-\x7e]+$/.test(entered)) {
      id('key-status').textContent =
        'That key was not used. Keys contain only letters, digits and symbols, without spaces.';
      return false;
    }
    const base = checkBase();
    if (!base) {
      id('key-status').textContent =
        'That key was not used. Correct the API base URL, then enter it again.';
      return false;
    }
    key = entered;
    keyBase = base;
    const saved = saveSession();
    showKey(saved ? keyMessage() : `${keyMessage()} This browser blocked session storage.`);
    return true;
  }

  // Returns the usable base URL, or '' after explaining the problem.
  function checkBase() {
    let base = '';
    let problem = '';
    try {
      base = readBase();
    } catch (error) {
      problem = error.message;
    }
    id('base-status').textContent = problem;
    baseInput.setAttribute('aria-invalid', String(Boolean(problem)));
    if (base && key && base !== keyBase)
      clearKey('Key cleared because the API base URL changed. Enter the key for the new server.');
    return base;
  }

  // Hides a key that a server echoes back, as is or escaped inside a JSON string.
  const hide = (text, secret) =>
    secret
      ? text
          .replaceAll(JSON.stringify(secret).slice(1, -1), '[API key hidden]')
          .replaceAll(secret, '[API key hidden]')
      : text;
  const shorten = (text) =>
    text.length > MAX_SHOWN ? `${text.slice(0, MAX_SHOWN)}\n… response shortened` : text;

  function connect() {
    try {
      const saved = JSON.parse(sessionStorage.getItem(STORAGE_KEY));
      if (saved && typeof saved.key === 'string' && typeof saved.base === 'string') {
        baseInput.value = saved.base;
        if (readBase() === saved.base && /^[\x21-\x7e]+$/.test(saved.key)) {
          key = saved.key;
          keyBase = saved.base;
          remember.checked = true;
          showKey(keyMessage());
        }
      }
    } catch {
      /* No usable saved key: start with none. */
    }
    if (!key) {
      // Browsers may restore form fields after a reload.
      baseInput.value = baseInput.defaultValue;
      remember.checked = false;
      clearKey('No key set.');
    }
    baseInput.addEventListener('change', checkBase);
    id('key-save').addEventListener('click', useKey);
    keyInput.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') useKey();
    });
    id('key-clear').addEventListener('click', () => {
      clearKey('Key cleared.');
      keyInput.focus();
    });
    remember.addEventListener('change', () => {
      const saved = saveSession();
      if (!saved)
        id('key-status').textContent =
          'This browser blocked session storage. The key stays in memory only.';
      else if (key) id('key-status').textContent = keyMessage();
    });
    // The back-forward cache must not bring a memory-only key back.
    addEventListener('pagehide', () => {
      if (!remember.checked) clearKey('No key set.');
    });
    for (const control of [baseInput, keyInput, remember, id('key-save')]) control.disabled = false;
  }

  function resolve(spec, value) {
    let current = value;
    while (current?.$ref) {
      current = current.$ref
        .slice(2)
        .split('/')
        .reduce((node, part) => node[part], spec);
    }
    return current;
  }

  const refName = (value) => value?.$ref?.split('/').pop();

  function typeName(spec, schema) {
    if (schema.$ref) return typeName(spec, resolve(spec, schema));
    if (schema.type === 'array') return `array of ${typeName(spec, schema.items ?? {})}`;
    return [].concat(schema.type ?? 'any').join(' or ');
  }

  function limits(spec, schema) {
    const node = resolve(spec, schema);
    const parts = [];
    if (node.description) parts.push(node.description.trim());
    if (node.minimum !== undefined || node.maximum !== undefined)
      parts.push(`Range: ${node.minimum ?? '…'} to ${node.maximum ?? '…'}.`);
    if (node.maxLength !== undefined) parts.push(`At most ${node.maxLength} characters.`);
    if (node.maxItems !== undefined) parts.push(`At most ${node.maxItems} items.`);
    if (node.enum) parts.push(`One of: ${node.enum.join(', ')}.`);
    return parts.join(' ');
  }

  function table(caption, head, rows) {
    return el(
      'table',
      {},
      el('caption', { textContent: caption, className: 'small' }),
      el(
        'thead',
        {},
        el('tr', {}, ...head.map((text) => el('th', { textContent: text, scope: 'col' }))),
      ),
      el(
        'tbody',
        {},
        ...rows.map((row) => el('tr', {}, ...row.map((text) => el('td', { textContent: text })))),
      ),
    );
  }

  // Properties of a schema, including those it inherits through allOf.
  function fields(spec, schema) {
    const node = resolve(spec, schema);
    const all = { properties: { ...node.properties }, required: [...(node.required ?? [])] };
    for (const part of node.allOf ?? []) {
      const inherited = fields(spec, part);
      Object.assign(all.properties, inherited.properties);
      all.required.push(...inherited.required);
    }
    return all;
  }

  const pretty = (text) => {
    try {
      return JSON.stringify(JSON.parse(text), null, 2);
    } catch {
      return text;
    }
  };

  const block = (label, text) => [
    el('h4', { textContent: label }),
    el('pre', { tabIndex: 0 }, el('code', { textContent: shorten(text) })),
  ];

  function describeFailure(response, text) {
    let error;
    try {
      ({ error } = JSON.parse(text));
    } catch {
      /* A gateway may answer with something else. */
    }
    const code = typeof error?.code === 'string' ? error.code : 'no error code';
    const message =
      typeof error?.message === 'string' ? error.message : 'The server sent no error message.';
    const advice = ACCESS_ERRORS[response.status] ?? '';
    const wait = response.headers.get('Retry-After');
    return `HTTP ${response.status} · ${code} · ${message} ${advice}${wait ? ` Retry after: ${wait}.` : ''}`.trim();
  }

  async function send({ path, method, needsKey }, body, button, status, output) {
    status.hidden = false;
    output.replaceChildren();
    if (needsKey && keyInput.value && !useKey()) {
      status.textContent = 'Not sent. Check the API key above.';
      return;
    }
    const hadKey = Boolean(key);
    const base = checkBase();
    if (!base) {
      status.textContent = 'Not sent. Correct the API base URL above.';
      return;
    }
    if (needsKey && hadKey && !key) {
      status.textContent =
        'Not sent. The API base URL changed, so the key was cleared. Enter the key for the new server.';
      return;
    }
    const url = base + path;
    const headers = { Accept: 'application/json' };
    const shown = [`${method} ${url}`, 'Accept: application/json'];
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
      shown.push('Content-Type: application/json');
    }
    if (needsKey && key) {
      headers.Authorization = `Bearer ${key}`;
      shown.push('Authorization: Bearer [API key hidden]');
    }
    status.textContent = 'Sending…';
    button.disabled = true;
    // Kept for this request, so replacing the key meanwhile cannot reveal the old one.
    const sentKey = needsKey ? key : '';
    const request = shown.join('\n') + (body === undefined ? '' : `\n\n${body}`);
    output.append(...block('Request', hide(request, sentKey)));
    try {
      const response = await fetch(url, {
        method,
        headers,
        body,
        credentials: 'omit',
        cache: 'no-store',
        redirect: 'error',
        referrerPolicy: 'no-referrer',
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
      const text = await response.text();
      status.textContent = response.ok
        ? `HTTP ${response.status} · Success`
        : hide(describeFailure(response, text), sentKey);
      output.append(...block('Response', hide(pretty(text), sentKey) || '(empty)'));
    } catch (error) {
      status.textContent =
        error.name === 'TimeoutError'
          ? 'No response after 60 seconds. The request was stopped.'
          : `No readable response from ${base}. Check that the server is running, that its EPSILON_API_ALLOWED_ORIGINS includes ${location.origin}, and that your browser may reach your local network. Some browsers block http servers from an https page.`;
    } finally {
      button.disabled = false;
    }
  }

  function renderOperation(spec, path, method, operation) {
    const name = operation.operationId;
    const needsKey = (operation.security ?? spec.security ?? []).some(
      (item) => 'bearerAuth' in item,
    );
    const article = el(
      'article',
      { className: 'api-operation', id: `operation-${name}` },
      el('h3', { textContent: `${method.toUpperCase()} ${path}` }),
      el('p', { textContent: operation.summary }),
    );
    if (operation.description) article.append(el('p', { textContent: operation.description }));
    article.append(
      el('p', {
        className: 'small',
        textContent: needsKey
          ? 'Needs an API key if the server sets one.'
          : 'Never needs an API key.',
      }),
    );

    let editor;
    if (operation.requestBody) {
      const content = resolve(spec, operation.requestBody).content['application/json'];
      const { properties, required } = fields(spec, content.schema);
      article.append(
        table(
          'Request body',
          ['Field', 'Type', 'Required', 'Details'],
          Object.entries(properties).map(([field, schema]) => [
            field,
            typeName(spec, schema),
            required.includes(field) ? 'Yes' : 'No',
            limits(spec, schema),
          ]),
        ),
      );
      editor = el('textarea', {
        id: `body-${name}`,
        rows: 6,
        spellcheck: false,
        value: JSON.stringify(content.example ?? {}, null, 2),
      });
      article.append(el('label', { htmlFor: editor.id, textContent: 'JSON body' }), editor);
    }
    article.append(
      el(
        'details',
        {},
        el('summary', { textContent: 'Responses' }),
        table(
          'Documented responses',
          ['Status', 'Meaning', 'Schema'],
          Object.entries(operation.responses).map(([status, value]) => {
            const response = resolve(spec, value);
            return [
              status,
              response.description,
              refName(response.content?.['application/json']?.schema) ?? 'object',
            ];
          }),
        ),
      ),
    );

    const button = el('button', {
      type: 'button',
      className: 'btn btn-primary',
      textContent: 'Send request',
    });
    button.setAttribute('aria-label', `Send ${method.toUpperCase()} ${path}`);
    const status = el('p', { className: 'api-status', hidden: true });
    status.setAttribute('role', 'status');
    const output = el('div', { className: 'api-result' });
    button.addEventListener('click', () =>
      send({ path, method: method.toUpperCase(), needsKey }, editor?.value, button, status, output),
    );
    article.append(button, status, output);
    return article;
  }

  async function renderContract() {
    const status = id('contract-status');
    status.textContent = 'Loading routes…';
    try {
      const response = await fetch('/api-docs/openapi.json', { credentials: 'omit' });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const spec = await response.json();
      const operations = Object.entries(spec.paths).flatMap(([path, item]) =>
        Object.entries(item).map(([method, operation]) =>
          renderOperation(spec, path, method, operation),
        ),
      );
      id('operations').replaceChildren(...operations);
      id('schema-list').replaceChildren(
        ...Object.entries(spec.components.schemas).map(([name, schema]) =>
          el(
            'details',
            {},
            el('summary', { textContent: name }),
            el(
              'pre',
              { tabIndex: 0 },
              el('code', { textContent: JSON.stringify(schema, null, 2) }),
            ),
          ),
        ),
      );
      status.textContent = '';
    } catch {
      status.textContent =
        'The routes could not be loaded. Reload the page, or open the OpenAPI contract linked above.';
    }
  }

  connect();
  // renderContract handles its own failures and reports them in the status area.
  void renderContract();
})();
