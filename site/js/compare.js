const stageGrid = document.getElementById('stage-grid');
const frameOld = document.getElementById('frame-old');
const frameNew = document.getElementById('frame-new');
const linkNew = document.getElementById('open-new-link');
const linkOld = document.getElementById('open-old-link');
const syncCheckbox = document.getElementById('sync-scroll');

const params = new URLSearchParams(window.location.search);
let currentLang = params.get('lang') === 'en' ? 'en' : 'ru';
let currentMode = ['split', 'new', 'old'].includes(params.get('mode')) ? params.get('mode') : 'split';
let currentDevice = params.get('device') === 'mobile' ? 'mobile' : 'desktop';
let currentTheme = ['auto', 'light', 'dark'].includes(params.get('theme')) ? params.get('theme') : 'auto';

function updateUrl() {
  const next = new URL(window.location.href);
  next.searchParams.set('lang', currentLang);
  next.searchParams.set('mode', currentMode);
  next.searchParams.set('device', currentDevice);
  next.searchParams.set('theme', currentTheme);
  history.replaceState(null, '', next);

  if (linkNew) {
    const themePart = currentTheme !== 'auto' ? `&theme=${currentTheme}` : '';
    linkNew.href = `./v2.html?lang=${currentLang}${themePart}`;
  }
  if (linkOld) {
    linkOld.href = `./index.html?lang=${currentLang}`;
  }
}

function setPressedGroup(selector, activeValue, attr) {
  document.querySelectorAll(selector).forEach((btn) => {
    btn.setAttribute('aria-pressed', String(btn.dataset[attr] === activeValue));
  });
}

function applyMode(mode) {
  currentMode = mode;
  stageGrid.dataset.mode = mode;
  setPressedGroup('[data-mode]', mode, 'mode');
  updateUrl();
}

function applyDevice(device) {
  currentDevice = device;
  stageGrid.dataset.device = device;
  setPressedGroup('[data-device]', device, 'device');
  updateUrl();
}

function applyTheme(theme) {
  currentTheme = theme;
  setPressedGroup('[data-theme]', theme, 'theme');
  const scheme = theme === 'auto' ? 'light dark' : theme;
  [frameOld, frameNew].forEach((frame) => {
    if (frame) frame.style.colorScheme = scheme;
  });
  frameNew?.contentWindow?.postMessage({ type: 'frazia-sync', theme }, window.location.origin);
  updateUrl();
}

function applyLanguage(lang, reloadOld = true) {
  currentLang = lang;
  setPressedGroup('[data-lang]', lang, 'lang');
  try {
    localStorage.setItem('voicehelper-language', lang);
  } catch { /* ignore */ }

  if (reloadOld && frameOld) {
    const oldLink = frameOld.contentDocument?.querySelector(`[data-language="${lang}"]`);
    if (oldLink) oldLink.click();
    else frameOld.src = `./index.html?lang=${lang}`;
  }

  frameNew?.contentWindow?.postMessage({ type: 'frazia-sync', lang }, window.location.origin);
  updateUrl();
}

function jumpToSection(sectionId) {
  const behavior = window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth';
  try {
    frameOld?.contentDocument?.getElementById(sectionId)?.scrollIntoView({ behavior, block: 'start' });
  } catch { /* cross-frame fallback */ }
  frameNew?.contentWindow?.postMessage({ type: 'frazia-sync', section: sectionId }, window.location.origin);
}

/* Proportional scroll synchronization between v1 and v2 */
let scrollLock = false;

function bindScrollSync(sourceFrame, targetFrame) {
  sourceFrame?.addEventListener('load', () => {
    const win = sourceFrame.contentWindow;
    const doc = sourceFrame.contentDocument?.documentElement;
    if (!win || !doc) return;

    win.addEventListener('scroll', () => {
      if (!syncCheckbox?.checked || scrollLock || currentMode !== 'split') return;
      const targetWin = targetFrame?.contentWindow;
      const targetDoc = targetFrame?.contentDocument?.documentElement;
      if (!targetWin || !targetDoc) return;

      const maxSource = Math.max(1, doc.scrollHeight - win.innerHeight);
      const ratio = win.scrollY / maxSource;
      const maxTarget = Math.max(0, targetDoc.scrollHeight - targetWin.innerHeight);

      scrollLock = true;
      targetWin.scrollTo({ top: ratio * maxTarget, behavior: 'auto' });
      requestAnimationFrame(() => { scrollLock = false; });
    }, { passive: true });
  });
}

document.querySelectorAll('[data-mode]').forEach((btn) => {
  btn.addEventListener('click', () => applyMode(btn.dataset.mode));
});

document.querySelectorAll('[data-device]').forEach((btn) => {
  btn.addEventListener('click', () => applyDevice(btn.dataset.device));
});

document.querySelectorAll('[data-theme]').forEach((btn) => {
  btn.addEventListener('click', () => applyTheme(btn.dataset.theme));
});

document.querySelectorAll('[data-lang]').forEach((btn) => {
  btn.addEventListener('click', () => applyLanguage(btn.dataset.lang, true));
});

document.querySelectorAll('[data-jump]').forEach((btn) => {
  btn.addEventListener('click', () => jumpToSection(btn.dataset.jump));
});

/* Initial boot */
const themeQuery = currentTheme !== 'auto' ? `&theme=${currentTheme}` : '';
frameOld.src = `./index.html?lang=${currentLang}`;
frameNew.src = `./v2.html?lang=${currentLang}${themeQuery}`;

bindScrollSync(frameOld, frameNew);
bindScrollSync(frameNew, frameOld);

frameNew.addEventListener('load', () => {
  applyTheme(currentTheme);
});

applyMode(currentMode);
applyDevice(currentDevice);
applyTheme(currentTheme);
applyLanguage(currentLang, false);
