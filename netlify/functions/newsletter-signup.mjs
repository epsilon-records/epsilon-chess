import { handleNewsletter } from '../lib/newsletter.mjs';
import { production, newsletterContext } from '../lib/newsletter-context.mjs';

export const config = {
  path: ['/api/newsletter-signup', '/api/newsletter-confirm', '/api/newsletter-stop'],
  method: 'POST',
};

export default async function handler(request, context) {
  if (!production(context)) return new Response(null, { status: 503 });
  try {
    return await handleNewsletter(request, newsletterContext(context));
  } catch {
    console.error('newsletter_unavailable');
    return new Response('Temporarily unavailable. Please try again later.', {
      status: 503, headers: { 'cache-control': 'no-store' },
    });
  }
}
