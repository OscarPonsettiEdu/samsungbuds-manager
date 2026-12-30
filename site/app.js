import { matchesRelease } from './verify.mjs';

const preview = document.querySelector('.preview');
const appearance = preview.querySelector('.appearance');
appearance.hidden = false;
const modes = appearance.querySelectorAll('button');
for (const mode of modes) {
  mode.addEventListener('click', () => {
    preview.classList.toggle('light', mode === modes[0]);
    for (const option of modes) option.setAttribute('aria-pressed', String(option === mode));
  });
}

// The menu bar shows the visitor's own time, like the one above this page.
document.querySelector('#clock').textContent =
  new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });

const fileInput = document.querySelector('#local-file');
const result = document.querySelector('#result');
const digest = document.querySelector('#digest');
if (window.crypto?.subtle) {
  document.querySelector('#checker').hidden = false;
  fileInput.addEventListener('change', async () => {
    const file = fileInput.files[0];
    result.textContent = '';
    if (!file) return;
    const mismatch = 'This file does not match MyBuds 1.4.2. Leave it closed and download the DMG again.';
    result.textContent = 'Checking…';
    try {
      const matches = await matchesRelease(file, Number(digest.dataset.bytes), digest.textContent);
      if (file !== fileInput.files[0]) return;
      result.textContent = matches ? 'Checksum matches the MyBuds 1.4.2 release.' : mismatch;
    } catch {
      if (file === fileInput.files[0]) result.textContent = 'Couldn’t read this file. Choose the DMG again.';
    }
  });
}

// Parts below the first screen rise as they arrive. Without this script, or with
// reduced motion, everything is simply there.
if ('IntersectionObserver' in window && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
  const once = new IntersectionObserver(entries => {
    let order = 0;
    for (const { isIntersecting, target } of entries) {
      if (!isIntersecting) continue;
      target.style.setProperty('--delay', order++ * 70 + 'ms');
      target.classList.replace('waiting', 'arrived');
      once.unobserve(target);
    }
  }, { rootMargin: '0px 0px -8% 0px' });
  for (const part of document.querySelectorAll('[data-rise]')) {
    if (part.getBoundingClientRect().top < innerHeight) continue;
    part.classList.add('waiting');
    once.observe(part);
  }
}

// A non-modal invitation. Direct links to installation and other sections stay clear.
const invite = document.querySelector('#invite');
const contribute = document.querySelector('#contribute');
if (typeof invite.showPopover === 'function') {
  const key = 'mybuds.contributor-invite.v1';
  let seen = false;
  try { seen = localStorage.getItem(key) === 'seen'; } catch {}
  invite.hidden = false;
  function showInvite() {
    seen = true;
    invite.showPopover();
    try { localStorage.setItem(key, 'seen'); } catch {}
  }
  contribute.setAttribute('aria-controls', invite.id);
  contribute.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    showInvite();
    invite.querySelector('button').focus({ preventScroll: true });
  });
  invite.addEventListener('toggle', () => {
    contribute.setAttribute('aria-expanded', String(invite.matches(':popover-open')));
  });
  if (!seen && !location.hash) {
    setTimeout(() => {
      if (seen || document.hidden || location.hash || document.activeElement !== document.body) return;
      // On short phone screens, wait for the download button to scroll clear.
      function offerWhenClear() {
        if (seen || location.hash) return;
        if (innerWidth <= 760 && document.querySelector('.actions').getBoundingClientRect().bottom > innerHeight - 255) {
          window.addEventListener('scroll', offerWhenClear, { once: true, passive: true });
          return;
        }
        if (document.activeElement === document.body) showInvite();
      }
      offerWhenClear();
    }, 3000);
  }
}
