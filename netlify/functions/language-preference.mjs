import { preferences } from '../lib/preferences.mjs';

export const config = { path: '/api/me/preferences' };

export default (request) =>
  preferences(request, { fetch, log: (level, event) => console[level](event) });
