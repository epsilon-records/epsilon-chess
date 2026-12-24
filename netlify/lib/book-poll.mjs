import { BOOK_FORM_ID, DELIVERY_URL, deliver } from './book-delivery.mjs';

const checkpoint = 'poll/v1';
const day = 86_400_000;
const consoleLog = (level, event, fields) => console[level](JSON.stringify({ event, ...fields }));

export async function poll({
  env,
  open,
  fetch = globalThis.fetch,
  now = Date.now,
  log = consoleLog,
  sleep,
}) {
  const check = env.BOOK_DELIVERY_MODE === 'check';
  if (!check && env.BOOK_DELIVERY_MODE !== 'poll') return;
  const start = env.BOOK_POLL_START;
  const cutoff = Date.parse(start);
  const valid = {
    NEWSLETTER_KIT_API_KEY: env.NEWSLETTER_KIT_API_KEY,
    NEWSLETTER_RESEND_API_KEY: check || env.NEWSLETTER_RESEND_API_KEY,
    BOOK_DELIVERY_URL: check || DELIVERY_URL.test(env.BOOK_DELIVERY_URL),
    BOOK_POLL_START:
      check ||
      (Number.isFinite(cutoff) && new Date(cutoff).toISOString() === start && cutoff >= day),
  };
  const missing = Object.keys(valid).filter((name) => !valid[name]);
  if (missing.length) return log('error', 'book_poll_misconfigured', { missing });
  if (!check && now() < cutoff) return;
  const deadline = now() + 20_000;
  try {
    const store = check ? null : open();
    let state = await store?.getWithMetadata(checkpoint, { type: 'json' });
    if (!check && !state) {
      const data = { start, after: null };
      const created = await store.setJSON(checkpoint, data, { onlyIfNew: true });
      if (!created.modified) return;
      state = { data, etag: created.etag };
    }
    if (state && state.data.start !== start) return log('error', 'book_poll_start_changed');
    for (let page = 0; page < 20 && now() < deadline; page++) {
      const cursor = state?.data.after;
      const url = new URL(`https://api.kit.com/v4/forms/${BOOK_FORM_ID}/subscribers`);
      url.searchParams.set('status', 'active');
      url.searchParams.set('per_page', check ? '1' : '2');
      // Kit accepts calendar dates only. Enforce the exact instant locally.
      if (!check)
        url.searchParams.set('added_after', new Date(cutoff - 2 * day).toISOString().slice(0, 10));
      if (cursor) url.searchParams.set('after', cursor);
      const response = await fetch(url, {
        headers: { 'X-Kit-Api-Key': env.NEWSLETTER_KIT_API_KEY },
        redirect: 'error',
        signal: AbortSignal.timeout(4000),
      });
      if (!response.ok) {
        log('error', 'book_poll_http_error', { status: response.status });
        if (cursor && [400, 422].includes(response.status)) {
          await store.setJSON(checkpoint, { start, after: null }, { onlyIfMatch: state.etag });
        }
        return;
      }
      const { subscribers, pagination } = await response.json();
      const after = pagination?.has_next_page ? pagination.end_cursor : null;
      if (
        !Array.isArray(subscribers) ||
        typeof pagination?.has_next_page !== 'boolean' ||
        (pagination.has_next_page && (typeof after !== 'string' || !after || after === cursor))
      ) {
        return log('error', 'book_poll_invalid_page');
      }
      if (check) return log('info', 'book_poll_access_ok');
      for (const reader of subscribers) {
        if (now() >= deadline) return; // Replay unfinished pages using the same delivery ledger.
        const added = Date.parse(reader?.added_at);
        if (
          !Number.isSafeInteger(reader?.id) ||
          reader.id <= 0 ||
          typeof reader.added_at !== 'string' ||
          !Number.isFinite(added) ||
          added > now()
        ) {
          log('error', 'book_poll_invalid_record');
          continue;
        }
        if (reader.state !== 'active' || added < cutoff) continue;
        await deliver(
          { id: reader.id, email: reader.email_address },
          { store, env, deadline: Math.min(deadline, now() + 8000), now, fetch, log, sleep },
        );
      }
      // A losing concurrent invocation must never overwrite a newer checkpoint.
      const data = { start, after };
      const write = await store.setJSON(checkpoint, data, { onlyIfMatch: state.etag });
      if (!write.modified || !after) return;
      state = { data, etag: write.etag };
    }
  } catch {
    log('error', 'book_poll_unavailable');
  }
}
