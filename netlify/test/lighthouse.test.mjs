import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

test('netlify.toml has one Lighthouse gate that blocks deploys scoring below 90', async () => {
  const toml = await readFile(new URL('../../netlify.toml', import.meta.url), 'utf8');
  const blocks = toml.split(/^(?=\[\[)/m).filter((block) => block.startsWith('[[plugins]]'));
  const gates = blocks.filter((block) => block.includes('package = "@netlify/plugin-lighthouse"'));
  assert.equal(gates.length, 1);
  const table = (name) => gates[0].split(`[${name}]\n`)[1].split(/^ *\[/m)[0].trim().split(/\n */);
  // A boolean flag would run the audit after the deploy, where it cannot block anything.
  assert.deepEqual(table('plugins.inputs'), ['fail_deploy_on_score_thresholds = "true"']);
  assert.deepEqual(table('plugins.inputs.thresholds'), [
    'performance = 0.9',
    'accessibility = 0.9',
    '"best-practices" = 0.9',
    'seo = 0.9',
  ]);
});
