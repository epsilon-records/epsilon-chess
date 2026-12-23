import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { THRESHOLDS, checkMedians, median } from '../../scripts/lighthouse-median.mjs';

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

test('netlify.toml has one Lighthouse gate, with the same thresholds as the median check', async () => {
  const toml = await readFile(new URL('../../netlify.toml', import.meta.url), 'utf8');
  const blocks = toml.split(/^(?=\[\[)/m).filter((block) => block.startsWith('[[plugins]]'));
  assert.equal(blocks.filter((block) => block.includes('package = "./mac-installer"')).length, 1);
  const gates = blocks.filter((block) => block.includes('package = "@netlify/plugin-lighthouse"'));
  assert.equal(gates.length, 1);
  assert.match(gates[0], /^ *fail_deploy_on_score_thresholds = "true"$/m);
  const thresholds = gates[0].split('[plugins.inputs.thresholds]')[1].split(/^ *\[/m)[0];
  assert.deepEqual(Object.fromEntries([...thresholds.matchAll(/^ *"?([\w-]+)"? = (\S+)$/gm)]
    .map(([, id, value]) => [id, Number(value)])), THRESHOLDS);
});
