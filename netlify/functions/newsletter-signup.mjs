import { handleNewsletter } from '../lib/newsletter.mjs';
import { production, newsletterContext } from '../lib/newsletter-context.mjs';
import { requestLocale, t } from '../lib/i18n.mjs';

export const config = {
  path: [
    '/api/v1/newsletter-signup',
    '/api/v1/newsletter-confirm',
    '/api/v1/newsletter-stop',
    '/api/newsletter-signup',
    '/api/newsletter-confirm',
    '/api/newsletter-stop',
  ],
  method: 'POST',
};

export default async function handler(request, context) {
  if (!production(context)) return new Response(null, { status: 503 });
  try {
    return await handleNewsletter(request, newsletterContext(context));
  } catch {
    console.error('newsletter_unavailable');
    return new Response(t(requestLocale(request), 'api', 'unavailable'), {
      status: 503,
      headers: { 'cache-control': 'no-store' },
    });
  }
}
