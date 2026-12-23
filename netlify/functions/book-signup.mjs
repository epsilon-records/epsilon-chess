import { signup } from '../lib/signup.mjs';
import { production, signupContext } from '../lib/signup-context.mjs';
import { requestLocale, t } from '../lib/i18n.mjs';

export const config = {
  path: ['/api/v1/book-signup', '/api/v1/book-confirm', '/api/book-signup', '/api/book-confirm'],
  method: 'POST',
};

export default async function handler(request, context) {
  if (!production(context)) return new Response(null, { status: 503 });
  try {
    return await signup(request, signupContext(context));
  } catch {
    console.error('signup_unavailable');
    return new Response(t(requestLocale(request), 'api', 'unavailable'), { status: 503 });
  }
}
