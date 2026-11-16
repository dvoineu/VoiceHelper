import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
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

assert.equal(calls.length, 0, 'construction must not send events');
assert.equal(values.size, 0, 'construction must not create an identifier');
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
client.download('zip', '1.1', '5');
assert.equal(calls.length, 3);
assert.ok(values.has('frazia-analytics-download'));

const unavailable = createAnalytics({
  storage: { getItem() { throw new Error('blocked'); } },
  crypto: {}, sendBeacon: () => { throw new Error('must not send'); },
  fetch: () => { throw new Error('must not send'); },
});
assert.doesNotThrow(() => unavailable.visit('en'));

let fallback;
const failingBeacon = createAnalytics({
  storage, crypto: { randomUUID: () => '7f8c14c5-c984-4c61-844c-06b83e28cc40' },
  sendBeacon: () => false,
  fetch: (url, options) => { fallback = { url, options }; return Promise.reject(new Error('offline')); },
});
assert.doesNotThrow(() => failingBeacon.download('zip', '1.1', '5'));
assert.equal(fallback.options.referrerPolicy, 'no-referrer');
assert.equal(fallback.options.keepalive, true);
await new Promise((resolve) => setTimeout(resolve, 0));
// Exercise the real page bootstrap with injected browser dependencies. No
// requests leave the test process, including for the production-origin fixture.
const appSource = await readFile(new URL('../site/js/app.js', import.meta.url), 'utf8');
const bootstrap = appSource.match(/function setupAnalytics\(\) \{[\s\S]*?\n\}/)?.[0];
assert.ok(bootstrap, 'the page analytics bootstrap must exist');
function runPage(origin, pathname, legacyChoice) {
  const pageValues = new Map(legacyChoice ? [['frazia-analytics-choice', legacyChoice]] : []);
  const requests = [];
  const listeners = new Map();
  const links = ['dmg', 'zip'].map(format => ({
    dataset: { release: format },
    addEventListener: (event, callback) => listeners.set(format, callback),
  }));
  const context = {
    createAnalytics, currentLanguage: 'en', release: { version: '1.1', build: '9' },
    location: { origin, pathname },
    document: {
      referrer: '', querySelectorAll: () => links,
      getElementById: () => { throw new Error('analytics must not depend on consent controls'); },
    },
    window: {
      localStorage: {
        getItem: key => pageValues.get(key) ?? null,
        setItem: (key, value) => pageValues.set(key, value),
      },
      crypto: { randomUUID: () => '7f8c14c5-c984-4c61-844c-06b83e28cc40' },
      fetch: () => { throw new Error('unexpected network fallback'); },
    },
    navigator: { sendBeacon: (url, body) => { requests.push(body); return true; } },
  };
  vm.runInNewContext(`${bootstrap}\nsetupAnalytics();`, context);
  return { context, pageValues, requests, listeners };
}
for (const legacyChoice of [undefined, 'allow', 'decline']) {
  const page = runPage('https://dvoineu.github.io', '/Frazia/', legacyChoice);
  assert.equal(page.requests.length, 1, 'visit captured without a consent action');
  page.context.release = { version: '1.2', build: '10' };
  page.listeners.get('dmg')();
  page.listeners.get('zip')();
  const events = await Promise.all(page.requests.map(async body => JSON.parse(await body.text())));
  assert.deepEqual(events.map(e => e.event), ['site_visited', 'download_clicked', 'download_clicked']);
  assert.equal(events[1].properties.release_version, '1.2-build.10');
  assert.equal(new Set(events.map(e => e.properties.distinct_id)).size, 1);
}
for (const [origin, path] of [['http://localhost:8000', '/Frazia/'], ['https://dvoineu.github.io', '/preview/']]) {
  const page = runPage(origin, path);
  assert.equal(page.requests.length, 0, 'preview origins do not send production events');
  assert.equal(page.listeners.size, 0);
  assert.equal(page.pageValues.size, 0);
}
console.log('site analytics tests passed');
