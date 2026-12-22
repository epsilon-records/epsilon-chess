import { signup } from '../lib/signup.mjs';
import { production, signupContext } from '../lib/signup-context.mjs';

export const config = { path: ['/api/book-signup', '/api/book-confirm'], method: 'POST' };

export default async function handler(request, context) {
  if (!production(context)) return new Response(null, { status: 503 });
  try {
    return await signup(request, signupContext(context));
  } catch {
    console.error('signup_unavailable');
    return new Response('Temporarily unavailable. Please try again later.', { status: 503 });
  }
}
