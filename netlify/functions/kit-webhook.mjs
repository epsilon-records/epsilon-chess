import { getDeployStore, getStore } from '@netlify/blobs';
import { handleKitWebhook } from '../lib/book-delivery.mjs';

export const config = { path: '/api/kit-webhook', method: 'POST' };

export default function kitWebhook(request, context) {
  // Previews keep their own records so a test can never mark a real reader as served.
  const open = context.deploy.context === 'production' ? getStore : getDeployStore;
  return handleKitWebhook(request, { store: open({ name: 'book-delivery', consistency: 'strong' }), env: process.env });
}
