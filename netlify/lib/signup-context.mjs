import { getStore } from '@netlify/blobs';

export function production(context) {
  return context.deploy.context === 'production' && context.deploy.published === true;
}

export function signupContext(context) {
  return {
    store: getStore({ name: 'book-delivery', consistency: 'strong' }),
    ip: context.ip,
    env: process.env,
    fetch,
    now: Date.now,
    log: (level, event) => console[level](event),
  };
}
