import { getStore } from '@netlify/blobs';

export function production(context) {
  return context.deploy.context === 'production' && context.deploy.published === true;
}

// Production logs carry event names, plus the names of any missing settings. Other fields are dropped.
export const eventLog = (level, event, fields) =>
  console[level]([event, ...(fields?.missing ?? [])].join(' '));

export function signupContext(context) {
  return {
    store: getStore({ name: 'book-delivery', consistency: 'strong' }),
    ip: context.ip,
    env: process.env,
    fetch,
    now: Date.now,
    log: eventLog,
  };
}
