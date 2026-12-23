import { getStore } from '@netlify/blobs';
import { STORE_NAME } from './newsletter.mjs';

export function production(context) {
  return context?.deploy?.context === 'production' && context?.deploy?.published === true;
}

export function newsletterContext(context) {
  return {
    store: getStore({ name: STORE_NAME, consistency: 'strong' }),
    ip: context.ip,
    env: process.env,
    fetch,
    now: Date.now,
    log: (level, event) => console[level](event),
  };
}
