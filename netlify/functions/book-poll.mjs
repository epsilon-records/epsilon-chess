import { getStore } from '@netlify/blobs';
import { poll } from '../lib/book-poll.mjs';

export const config = { schedule: '*/5 * * * *' };

export default async function bookPoll(_request, context) {
  if (context.deploy.context !== 'production' || context.deploy.published !== true) return;
  await poll({
    env: process.env,
    log: (level, event) => console[level](event),
    open: () => getStore({ name: 'book-delivery', consistency: 'strong' }),
  });
}
