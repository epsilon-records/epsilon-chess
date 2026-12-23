const ENDPOINT = 'https://api.resend.com/emails';
const BACKOFF_MS = [500, 1500];
const REQUEST_TIMEOUT_MS = 4000;

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// How to treat a failed response. `transient` is retried here and then by Kit. `blocked` needs the
// owner (key, domain or quota), so only Kit's slower retries can help. `rejected` will never succeed.
function classify(status, name) {
  if (status === 409 && name === 'invalid_idempotent_request') return 'duplicate';
  if (/quota/.test(name)) return 'blocked';
  if (status === 408 || status === 409 || status === 429 || status >= 500) return 'transient';
  if (status === 400 || status === 422) return 'rejected';
  return 'blocked';
}

// Resolves to { outcome: 'sent' | 'duplicate' | 'transient' | 'blocked' | 'rejected', ... } and never throws.
export async function sendEmail(
  message,
  {
    apiKey,
    idempotencyKey,
    deadline,
    onRetry = () => {},
    fetch = globalThis.fetch,
    sleep = pause,
    now = Date.now,
  },
) {
  for (let attempt = 1; ; attempt++) {
    let result;
    let retryAfter = 0;
    try {
      const response = await fetch(ENDPOINT, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${apiKey}`,
          'content-type': 'application/json',
          'idempotency-key': idempotencyKey,
        },
        body: JSON.stringify(message),
        signal: AbortSignal.timeout(Math.max(1, Math.min(REQUEST_TIMEOUT_MS, deadline - now()))),
      });
      // Resend's error message can quote the request, so only its short name leaves this function.
      const body = await response.json().catch(() => ({}));
      if (response.ok) return { outcome: 'sent', attempt, emailId: body?.id };
      const error = /^\w{1,64}$/.test(body?.name) ? body.name : 'unknown';
      result = {
        outcome: classify(response.status, error),
        attempt,
        status: response.status,
        error,
      };
      retryAfter = Number(response.headers.get('retry-after')) * 1000 || 0;
    } catch (cause) {
      result = { outcome: 'transient', attempt, error: cause?.name ?? 'network_error' };
    }
    if (result.outcome !== 'transient' || attempt > BACKOFF_MS.length) return result;
    const wait = Math.max(BACKOFF_MS[attempt - 1], retryAfter);
    if (now() + wait >= deadline) return result;
    onRetry(result);
    await sleep(wait);
  }
}
