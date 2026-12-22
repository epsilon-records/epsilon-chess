import { drain } from '../lib/signup.mjs';
import { production, signupContext } from '../lib/signup-context.mjs';

export const config = { schedule: '*/5 * * * *' };

export default async function retries(_request, context) {
  if (!production(context)) return;
  try {
    await drain(signupContext(context));
  } catch {
    console.error('signup_queue_unavailable');
  }
}
