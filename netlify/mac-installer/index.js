import { buildMac } from '../build-mac.mjs';

// Netlify provides the site-scoped Blobs context to build plugins.
export async function onPostBuild({ constants }) {
  await buildMac(constants.PUBLISH_DIR, process.env, async (key) => {
    const { getStore } = await import('@netlify/blobs');
    return getStore('mac-installers').get(key, { type: 'arrayBuffer' });
  });
}
