import test from 'node:test';
import assert from 'node:assert/strict';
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
