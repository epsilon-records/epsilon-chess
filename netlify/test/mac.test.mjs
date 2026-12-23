import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { copyFile, mkdir, mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { buildMac } from '../build-mac.mjs';

const bytes = Buffer.from('fixture installer');
const release = {
  version: '1.2.3',
  build: '4',
  teamId: '0123456789',
  approved: true,
  submissionId: '12345678-1234-1234-1234-123456789abc',
  filename: 'EpsilonChess-v1.2.3-macOS-universal.pkg',
  sha256: createHash('sha256').update(bytes).digest('hex'),
};

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'mac-site-'));
  t.after(() => rm(root, { recursive: true }));
  await copyFile(new URL('../../public/index.html', import.meta.url), join(root, 'index.html'));
  return root;
}

for (const [name, approval, data, context = 'production'] of [
  ['missing approval', undefined, bytes],
  ['invalid', '{', bytes],
  ['unapproved', { ...release, approved: false }, bytes],
  ['preview', release, bytes, 'deploy-preview'],
  ['external', { ...release, filename: 'https://example.org/a.pkg' }, bytes],
  ['missing package', release, null],
  ['corrupt', release, Buffer.from('modified')],
  ['unauthorized', release, new Error('403')],
]) {
  test(name, async (t) => {
    const root = await fixture(t);
    let reads = 0;
    await buildMac(
      root,
      {
        CONTEXT: context,
        MAC_PUBLIC_APPROVAL: approval === '{' ? approval : JSON.stringify(approval),
      },
      async () => {
        reads++;
        if (data instanceof Error) throw data;
        return data;
      },
    );
    if (data === bytes) assert.equal(reads, 0);
    assert.deepEqual(await readdir(root), ['index.html']);
    assert.doesNotMatch(
      await readFile(join(root, 'index.html'), 'utf8'),
      /Download for macOS|\.pkg/,
    );
  });
}

test('verified public bytes and first-party hero link', async (t) => {
  const root = await fixture(t);
  await buildMac(
    root,
    { CONTEXT: 'production', MAC_PUBLIC_APPROVAL: JSON.stringify(release) },
    async (key) => (key === release.sha256 ? bytes : null),
  );
  const html = await readFile(join(root, 'index.html'), 'utf8');
  assert.ok(
    html.includes(
      `href="/downloads/${release.sha256}/${release.filename}" download="${release.filename}">Download for macOS</a>`,
    ),
  );
  assert.ok(html.includes(release.sha256));
  assert.deepEqual(
    await readFile(join(root, 'downloads', release.sha256, release.filename)),
    bytes,
  );
  const config = await readFile(new URL('../../netlify.toml', import.meta.url), 'utf8');
  const headers = config.split('for = "/downloads/*"')[1];
  assert.match(headers, /Content-Disposition = "attachment"/);
  assert.match(headers, /Content-Type = "application\/octet-stream"/);
  assert.match(headers, /X-Content-Type-Options = "nosniff"/);
});

test('Netlify plugin reads the private object using build credentials', async (t) => {
  const root = await fixture(t);
  const { onPostBuild } = await import('../mac-installer/index.js');
  const original = process.env;
  t.after(() => {
    process.env = original;
  });
  process.env = {
    ...original,
    CONTEXT: 'production',
    MAC_PUBLIC_APPROVAL: JSON.stringify(release),
    NETLIFY_BLOBS_CONTEXT: Buffer.from(
      JSON.stringify({
        apiURL: 'https://api.example.test',
        siteID: 'fixture',
        token: 'fixture',
      }),
    ).toString('base64'),
  };
  const requests = [];
  t.mock.method(globalThis, 'fetch', async (url) => {
    requests.push(String(url));
    return requests.length === 1
      ? Response.json({ url: 'https://private.example.test/fixture' })
      : new Response(bytes);
  });
  await onPostBuild({ constants: { PUBLISH_DIR: root } });
  assert.equal(requests.length, 2);
  assert.ok(requests[0].includes('mac-installers') && requests[0].includes(release.sha256));
  assert.deepEqual(
    await readFile(join(root, 'downloads', release.sha256, release.filename)),
    bytes,
  );
});

test('localized pages get the same verified link in their language', async (t) => {
  const root = await fixture(t);
  for (const locale of ['nl', 'de']) {
    await mkdir(join(root, locale));
    await copyFile(
      new URL(`../../public/${locale}/index.html`, import.meta.url),
      join(root, locale, 'index.html'),
    );
  }
  await buildMac(
    root,
    { CONTEXT: 'production', MAC_PUBLIC_APPROVAL: JSON.stringify(release) },
    async () => bytes,
  );
  for (const [locale, label] of [
    ['nl', 'Download voor macOS'],
    ['de', 'Für macOS herunterladen'],
  ]) {
    const html = await readFile(join(root, locale, 'index.html'), 'utf8');
    assert.ok(
      html.includes(
        `href="/downloads/${release.sha256}/${release.filename}" download="${release.filename}">${label}</a>`,
      ),
    );
    assert.doesNotMatch(html, /<!-- mac-/);
  }
});
