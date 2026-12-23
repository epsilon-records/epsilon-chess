import { getStore } from '@netlify/blobs';
import { handleKitWebhook } from '../lib/book-delivery.mjs';

export const config = { path: '/api/kit-webhook', method: 'POST' };

export default function kitWebhook(request, context) {
  if (
    process.env.BOOK_DELIVERY_MODE !== 'webhook' ||
    context.deploy.context !== 'production' ||
    context.deploy.published !== true
  )
    return new Response(null, { status: 503 });
  return handleKitWebhook(request, {
    store: getStore({ name: 'book-delivery', consistency: 'strong' }),
    env: process.env,
  });
}
