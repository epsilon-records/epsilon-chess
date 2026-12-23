import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { THRESHOLDS, checkMedians, median, serve } from '../../scripts/lighthouse-median.mjs';

const perfect = { performance: 1, accessibility: 1, 'best-practices': 1, seo: 1 };

test('one slow run does not fail the median, two do', () => {
  assert.equal(median([1, 0.9, 0.95]), 0.95);
  const slow = { ...perfect, performance: 0.99 };
  assert.ok(checkMedians([perfect, slow, perfect]).every(({ pass }) => pass));
  assert.deepEqual(checkMedians([slow, perfect, slow]).filter(({ pass }) => !pass).map(({ id }) => id), ['performance']);
});

test('a missing score is an error', () => {
  assert.throws(() => checkMedians([perfect, { ...perfect, seo: null }, perfect]), /no seo score/);
  assert.throws(() => checkMedians([]), /no performance score/);
});

test('the audit server only serves files in the site', async (t) => {
  const server = await serve(fileURLToPath(new URL('../../public', import.meta.url)));
  t.after(() => { server.close(); server.closeAllConnections(); });
  const status = async (path) => (await fetch(`http://127.0.0.1:${server.address().port}${path}`)).status;
  assert.equal(await status('/'), 200);
  assert.equal(await status('/styles.css'), 200);
  assert.equal(await status('/..%2Fnetlify.toml'), 404);
});

test('netlify.toml has one Lighthouse gate, with the same thresholds as the median check', async () => {
  const toml = await readFile(new URL('../../netlify.toml', import.meta.url), 'utf8');
  const blocks = toml.split(/^(?=\[\[)/m).filter((block) => block.startsWith('[[plugins]]'));
  assert.equal(blocks.filter((block) => block.includes('package = "./mac-installer"')).length, 1);
  const gates = blocks.filter((block) => block.includes('package = "@netlify/plugin-lighthouse"'));
  assert.equal(gates.length, 1);
  const table = (name) => gates[0].split(`[${name}]\n`)[1].split(/^ *\[/m)[0];
  assert.equal(table('plugins.inputs').trim(), 'fail_deploy_on_score_thresholds = "true"');
  const thresholds = table('plugins.inputs.thresholds');
  assert.deepEqual(Object.fromEntries([...thresholds.matchAll(/^ *"?([\w-]+)"? = (\S+)$/gm)]
    .map(([, id, value]) => [id, Number(value)])), THRESHOLDS);
});
