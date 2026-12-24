import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { UPSTREAM } from '../lib/preferences.mjs';
import { config as newsletterSignup } from '../functions/newsletter-signup.mjs';
import { config as newsletterStatus } from '../functions/newsletter-status.mjs';
import { config as bookSignup } from '../functions/book-signup.mjs';
import { config as preferences } from '../functions/language-preference.mjs';
import { config as kitWebhook } from '../functions/kit-webhook.mjs';

const paths = (config) => [config.path].flat();

test('canonical /api/v1 routes and unversioned aliases are both registered', () => {
  assert.deepEqual(paths(newsletterSignup).sort(), [
    '/api/newsletter-confirm',
    '/api/newsletter-signup',
    '/api/newsletter-stop',
    '/api/v1/newsletter-confirm',
    '/api/v1/newsletter-signup',
    '/api/v1/newsletter-stop',
  ]);
  assert.deepEqual(paths(newsletterStatus).sort(), [
    '/api/newsletter-status',
    '/api/v1/newsletter-status',
  ]);
  assert.deepEqual(paths(bookSignup).sort(), [
    '/api/book-confirm',
    '/api/book-signup',
    '/api/v1/book-confirm',
    '/api/v1/book-signup',
  ]);
  assert.deepEqual(paths(preferences).sort(), ['/api/me/preferences', '/api/v1/me/preferences']);
  assert.equal(newsletterSignup.method, 'POST');
  assert.equal(newsletterStatus.method, 'GET');
  assert.equal(bookSignup.method, 'POST');
  assert.equal(preferences.method, undefined);
});

test('the Kit provider webhook remains unversioned', () => {
  assert.equal(kitWebhook.path, '/api/kit-webhook');
  assert.equal(kitWebhook.method, 'POST');
});

test('every EpsilonKit ID call uses /api/v1', () => {
  // EpsilonKit ID serves only versioned routes (epsilon-records/epsilonkit-id#19), and
  // answers unversioned /api/* paths with 404 and no redirect.
  assert.equal(UPSTREAM, 'https://epsilonkit.id/api/v1/me/preferences');
  const root = path.resolve(import.meta.dirname, '../..');
  const text = /\.(mjs|js|ts|md|html|json|swift|toml|ya?ml)$/;
  const skipped = new Set(['node_modules', '.git', '.build', 'build', 'target', 'dist']);
  const offenders = [];
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      if (skipped.has(entry.name)) continue;
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (text.test(entry.name))
        for (const [url, suffix] of readFileSync(full, 'utf8').matchAll(
          /epsilonkit\.id(\/api\/[\w/.-]*)?/g,
        ))
          if (suffix && !suffix.startsWith('/api/v1/'))
            offenders.push(`${path.relative(root, full)}: ${url}`);
    }
  };
  for (const dir of ['docs', 'netlify', 'public', 'scripts', 'sdk']) walk(path.join(root, dir));
  assert.deepEqual(offenders, [], 'unversioned EpsilonKit ID routes would return 404');
});
