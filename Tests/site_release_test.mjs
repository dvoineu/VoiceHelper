import assert from 'node:assert/strict';
import {
  RELEASE_CACHE_TTL_MS,
  compareRelease,
  parseRelease,
  shouldAcceptRelease,
} from '../site/js/release.mjs';

const REPO = 'dvoineu/VoiceHelper-downloads';

function makeReleasePayload(version, build, overrides = {}) {
  const tag = `v${version}-build.${build}`;
  const base = `https://github.com/${REPO}/releases/download/${tag}`;
  const stem = `Frazia-${version}-${build}-arm64`;
  return {
    tag_name: tag,
    draft: false,
    prerelease: false,
    html_url: `https://github.com/${REPO}/releases/tag/${tag}`,
    assets: [
      { name: `${stem}.dmg`, browser_download_url: `${base}/${stem}.dmg` },
      { name: `${stem}.zip`, browser_download_url: `${base}/${stem}.zip` },
      { name: 'INSTALL.txt', browser_download_url: `${base}/INSTALL.txt` },
      { name: 'SHA256SUMS', browser_download_url: `${base}/SHA256SUMS` },
    ],
    ...overrides,
  };
}

assert.equal(RELEASE_CACHE_TTL_MS, 5 * 60 * 1000);
assert.ok(compareRelease({ version: '1.1', build: '9' }, { version: '1.1', build: '8' }) > 0);
assert.ok(compareRelease({ version: '1.1', build: '10' }, { version: '1.1', build: '9' }) > 0);
assert.ok(compareRelease({ version: '1.2', build: '1' }, { version: '1.1', build: '99' }) > 0);
assert.equal(compareRelease({ version: '1.1', build: '9' }, { version: '1.1', build: '9' }), 0);
assert.ok(compareRelease({ version: '1.1', build: '8' }, { version: '1.1', build: '9' }) < 0);

const build9 = parseRelease(makeReleasePayload('1.1', '9'), REPO);
assert.ok(build9);
assert.equal(build9.version, '1.1');
assert.equal(build9.build, '9');
assert.equal(
  build9.links.dmg,
  `https://github.com/${REPO}/releases/download/v1.1-build.9/Frazia-1.1-9-arm64.dmg`,
);

// Stale CDN or cached payloads must never downgrade embedded links.
const staleBuild8 = parseRelease(makeReleasePayload('1.1', '8'), REPO);
assert.equal(shouldAcceptRelease(staleBuild8, { version: '1.1', build: '9' }), false);
assert.equal(shouldAcceptRelease(build9, { version: '1.1', build: '9' }), true);

const newerBuild10 = parseRelease(makeReleasePayload('1.1', '10'), REPO);
assert.equal(shouldAcceptRelease(newerBuild10, { version: '1.1', build: '9' }), true);

// Drafts, prereleases, incomplete assets, and unexpected origins are rejected.
assert.equal(parseRelease(makeReleasePayload('1.1', '10', { draft: true }), REPO), null);
assert.equal(parseRelease(makeReleasePayload('1.1', '10', { prerelease: true }), REPO), null);
assert.equal(parseRelease(makeReleasePayload('1.1', '10', { assets: [] }), REPO), null);
assert.equal(
  parseRelease(
    makeReleasePayload('1.1', '10', {
      assets: [
        { name: 'Frazia-1.1-10-arm64.dmg', browser_download_url: 'https://evil.example/Frazia.dmg' },
        { name: 'Frazia-1.1-10-arm64.zip', browser_download_url: 'https://evil.example/Frazia.zip' },
        { name: 'INSTALL.txt', browser_download_url: 'https://evil.example/INSTALL.txt' },
        { name: 'SHA256SUMS', browser_download_url: 'https://evil.example/SHA256SUMS' },
      ],
    }),
    REPO,
  ),
  null,
);

console.log('site release resolution tests passed');
