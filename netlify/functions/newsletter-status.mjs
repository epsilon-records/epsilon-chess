import { publicOpen } from '../lib/newsletter.mjs';
import { production } from '../lib/newsletter-context.mjs';

export const config = {
  path: ['/api/v1/newsletter-status', '/api/newsletter-status'],
  method: 'GET',
};

export default function status(_request, context) {
  const open = production(context) && publicOpen(process.env);
  return Response.json({ open }, { headers: { 'cache-control': 'no-store' } });
}
