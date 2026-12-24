// Same-origin route to the central language preference. epsilonkit.id sends no CORS headers,
// so its contract (epsilonkit-id docs/preferences.md) asks other origins to proxy it.
// It holds no credential of its own and never logs or stores the caller's token.
// EpsilonKit ID serves only versioned routes; unversioned /api/* paths were removed with no
// redirect (epsilon-records/epsilonkit-id#19), so this must stay on /api/v1/.
export const UPSTREAM = 'https://epsilonkit.id/api/v1/me/preferences';

const reply = (status, body, headers) =>
  new Response(body, {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      vary: 'Authorization',
      ...headers,
    },
  });
const error = (status, code, headers) => reply(status, JSON.stringify({ error: code }), headers);

export async function preferences(request, { fetch, log, timeout = 4000 }) {
  const { method } = request;
  if (method !== 'GET' && method !== 'PUT')
    return error(405, 'METHOD_NOT_ALLOWED', { allow: 'GET, PUT' });
  const authorization = request.headers.get('authorization') ?? '';
  if (!/^Bearer [\w.~+/=-]{1,8192}$/i.test(authorization)) return error(401, 'UNAUTHENTICATED');
  const headers = { authorization, accept: 'application/json' };
  let body;
  if (method === 'PUT') {
    if (
      request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json'
    )
      return error(415, 'UNSUPPORTED_MEDIA_TYPE');
    if (Number(request.headers.get('content-length')) > 256) return error(413, 'TOO_LARGE');
    let language;
    try {
      language = JSON.parse(await request.text()).language;
    } catch {
      // Invalid JSON is rejected below.
    }
    if (typeof language !== 'string' || language.length > 35) return error(400, 'INVALID_LANGUAGE');
    body = JSON.stringify({ language });
    headers['content-type'] = 'application/json';
  }
  try {
    // A redirect must never carry the token to another address.
    const response = await fetch(UPSTREAM, {
      method,
      headers,
      body,
      redirect: 'error',
      signal: AbortSignal.timeout(timeout),
    });
    return reply(response.status, JSON.stringify(await response.json()));
  } catch {
    log('warn', 'preferences_unavailable');
    return error(502, 'PREFERENCES_UNAVAILABLE');
  }
}
