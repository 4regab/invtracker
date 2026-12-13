// Helpers for the product combobox in StockMovementSheet.
// Esc normally closes the whole sheet (ui.js). While the product list is open, Esc should only close the list.

let ref = null;

function onKeyDown(e) {
  if (!ref) return;
  const t = e.target;
  if (!(t instanceof Element) || !t.matches('[role="combobox"]')) return;
  if (e.key === 'Escape') {
    if (t.getAttribute('aria-expanded') !== 'true') return;
    // Runs on window in the capture phase, so it sees Esc before ui.js does.
    e.stopPropagation();
    e.preventDefault();
    ref.invokeMethodAsync('CloseList');
  } else if (e.key === 'Enter') {
    // Enter in the product box picks an option; it must never submit the form. The event still reaches Blazor.
    e.preventDefault();
  }
}

export function init(dotnetRef) {
  ref = dotnetRef;
  window.addEventListener('keydown', onKeyDown, true);
}

export function dispose() {
  window.removeEventListener('keydown', onKeyDown, true);
  ref = null;
}

// Below sm the option list is part of the page flow (not a popover), so put the field at the top of the sheet body to leave room for it.
export function revealField(el) {
  if (!el || window.matchMedia('(min-width: 40rem)').matches) return;
  const calm = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  el.scrollIntoView({ block: 'start', behavior: calm ? 'auto' : 'smooth' });
}

export function scrollToOption(id) {
  document.getElementById(id)?.scrollIntoView({ block: 'nearest' });
}

// Counts the "after" number from its old value to the new one. Blazor has already drawn the final value,
// so skipping the animation (reduced motion, or nothing changed) leaves the right number on screen.
const counting = new WeakMap();

export function countTo(el, from, to) {
  const node = el?.firstChild;
  if (!node) return;
  cancelAnimationFrame(counting.get(el));
  if (from === to || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  const start = performance.now();
  const duration = 260;
  const show = (n) => { node.nodeValue = n.toLocaleString('en-PH'); };
  const tick = (now) => {
    const p = Math.min(1, (now - start) / duration);
    show(Math.round(from + (to - from) * (1 - Math.pow(1 - p, 4))));
    if (p < 1) counting.set(el, requestAnimationFrame(tick));
  };
  counting.set(el, requestAnimationFrame(tick));
}
