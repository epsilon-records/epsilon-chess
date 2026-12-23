import { drain } from '../lib/newsletter.mjs';
import { production, newsletterContext } from '../lib/newsletter-context.mjs';

export const config = { schedule: '*/5 * * * *' };

export default async function retries(_request, context) {
  if (!production(context)) return;
  try {
    await drain(newsletterContext(context));
  } catch {
    console.error('newsletter_retry_unavailable');
  }
}
