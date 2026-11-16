import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

const source = await readFile(new URL('../site/js/analytics-link.mjs', import.meta.url), 'utf8');
const visitor = '7f8c14c5-c984-4c61-844c-06b83e28cc40';
const state = 'a1530f25-6223-4abb-92cf-8a44c1ae89ae';

function run(values, hash = `#state=${state}`) {
  const elements = Object.fromEntries(['title', 'message', 'connect'].map(id => [id, { hidden: true }]));
  const document = { documentElement: {}, getElementById: id => elements[id] };
  let cleared = false;
  vm.runInNewContext(source, {
    localStorage: { getItem: key => values[key] ?? null },
    document, location: { hash, pathname: '/Frazia/analytics-link.html' },
    history: { replaceState: () => { cleared = true; } },
    URLSearchParams, Date, Number, encodeURIComponent,
  });
  return { elements, cleared };
}

const values = { 'frazia-analytics-id': visitor, 'frazia-analytics-download': String(Date.now()) };
const valid = run(values);
assert.equal(valid.elements.connect.hidden, false);
assert.equal(valid.elements.connect.href, `frazia://analytics-link?state=${state}&visitor=${visitor}`);
assert.equal(valid.cleared, true);
assert.equal(run({ ...values, 'frazia-analytics-choice': 'decline' }).elements.connect.hidden, false);
assert.equal(run({ ...values, 'frazia-analytics-id': undefined }).elements.connect.hidden, true);
assert.equal(run({ ...values, 'frazia-analytics-download': undefined }).elements.connect.hidden, true);
assert.equal(run({ ...values, 'frazia-analytics-download': String(Date.now() + 60_000) }).elements.connect.hidden, true);
assert.equal(run({ ...values, 'frazia-analytics-download': String(Date.now() - 25 * 60 * 60 * 1000) }).elements.connect.hidden, true);
assert.equal(run(values, '#state=invalid').elements.connect.hidden, true);
console.log('analytics handoff page tests passed');
