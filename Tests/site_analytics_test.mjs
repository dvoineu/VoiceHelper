import assert from 'node:assert/strict';
import { createAnalytics, referrerCategory } from '../site/js/analytics.mjs';

assert.equal(referrerCategory('https://www.google.com/search?q=private'), 'search');
assert.equal(referrerCategory('https://github.com/private/repository'), 'github');
assert.equal(referrerCategory('https://google.com.evil.test/?email=private'), 'other');
assert.equal(referrerCategory(''), 'unknown');

const values = new Map();
const storage = {
  getItem: (key) => values.get(key) ?? null,
  setItem: (key, value) => values.set(key, value),
  removeItem: (key) => values.delete(key),
};
const calls = [];
const client = createAnalytics({
  storage,
  crypto: { randomUUID: () => '7f8c14c5-c984-4c61-844c-06b83e28cc40' },
  sendBeacon: (url, body) => { calls.push({ url, body }); return true; },
  fetch: () => { throw new Error('unexpected fallback'); },
});

client.visit('en');
assert.equal(calls.length, 0, 'no events without permission');
assert.equal(values.size, 0, 'no identifier without permission');
client.setEnabled(true);
client.visit('ru', 'https://www.google.com/search?q=secret');
client.download('dmg', '1.1', '5');
client.download('install', '1.1', '5');
assert.equal(calls.length, 2, 'only real installer formats are tracked');
const first = JSON.parse(await calls[0].body.text());
const second = JSON.parse(await calls[1].body.text());
assert.equal(first.event, 'site_visited');
assert.equal(first.properties.language, 'ru');
assert.equal(first.properties.referrer_category, 'search');
assert.ok(!JSON.stringify(first).includes('secret'));
assert.equal(first.properties.$geoip_disable, true);
assert.equal(second.properties.distinct_id, first.properties.distinct_id);
assert.equal(second.properties.release_version, '1.1-build.5');
assert.ok(!JSON.stringify(second).includes('clipboard'));
client.setEnabled(false);
assert.equal(values.size, 0, 'disabling removes the identifier');
client.download('zip', '1.1', '5');
assert.equal(calls.length, 2);

const unavailable = createAnalytics({
  storage: { getItem() { throw new Error('blocked'); } },
  crypto: {}, sendBeacon: () => { throw new Error('must not send'); },
  fetch: () => { throw new Error('must not send'); }, enabled: true,
});
assert.doesNotThrow(() => unavailable.visit('en'));

let fallback;
const failingBeacon = createAnalytics({
  storage, crypto: { randomUUID: () => '7f8c14c5-c984-4c61-844c-06b83e28cc40' },
  sendBeacon: () => false,
  fetch: (url, options) => { fallback = { url, options }; return Promise.reject(new Error('offline')); },
  enabled: true,
});
assert.doesNotThrow(() => failingBeacon.download('zip', '1.1', '5'));
assert.equal(fallback.options.referrerPolicy, 'no-referrer');
assert.equal(fallback.options.keepalive, true);
await new Promise((resolve) => setTimeout(resolve, 0));
console.log('site analytics tests passed');
