import { getStore } from '@netlify/blobs';
import { poll } from '../lib/book-poll.mjs';
import { eventLog } from '../lib/signup-context.mjs';

export const config = { schedule: '*/5 * * * *' };

export default async function bookPoll(_request, context) {
  if (context.deploy.context !== 'production' || context.deploy.published !== true) return;
  await poll({
    env: process.env,
    log: eventLog,
    open: () => getStore({ name: 'book-delivery', consistency: 'strong' }),
  });
}
