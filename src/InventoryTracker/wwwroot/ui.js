// Focus trap, Escape to close and body scroll lock for Sheet and ConfirmDialog.
// Overlays can stack (a confirm dialog over a sheet); only the top one reacts to the keyboard.

const FOCUSABLE =
  'a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

const stack = [];
let nextId = 1;

function isVisible(el) {
  return el.getClientRects().length > 0;
}

function focusables(root) {
  return [...root.querySelectorAll(FOCUSABLE)].filter(isVisible);
}

function onKeyDown(e) {
  const top = stack[stack.length - 1];
  if (!top) return;

  if (e.key === 'Escape') {
    e.preventDefault();
    e.stopPropagation();
    top.ref.invokeMethodAsync('RequestClose');
    return;
  }

  if (e.key !== 'Tab') return;
  const items = focusables(top.panel);
  if (items.length === 0) {
    e.preventDefault();
    top.panel.focus();
    return;
  }
  const first = items[0];
  const last = items[items.length - 1];
  const active = document.activeElement;
  const outside = !top.panel.contains(active);
  if (e.shiftKey && (active === first || active === top.panel || outside)) {
    e.preventDefault();
    last.focus();
  } else if (!e.shiftKey && (active === last || outside)) {
    e.preventDefault();
    first.focus();
  }
}

export function trap(panel, ref) {
  if (stack.length === 0) {
    document.addEventListener('keydown', onKeyDown, true);
    document.documentElement.classList.add('scroll-locked');
  }
  const id = nextId++;
  stack.push({ id, panel, ref, previous: document.activeElement });

  // On touch screens, focusing an input would pop the keyboard over the sheet, so focus the panel instead.
  const touch = window.matchMedia('(pointer: coarse)').matches;
  const target = touch
    ? panel
    : panel.querySelector('[data-autofocus]') ||
      focusables(panel.querySelector('.sheet-body') || panel)[0] ||
      focusables(panel)[0] ||
      panel;
  target.focus({ preventScroll: true });
  return id;
}

export function release(id) {
  const index = stack.findIndex((s) => s.id === id);
  if (index < 0) return;
  const [entry] = stack.splice(index, 1);
  if (stack.length === 0) {
    document.removeEventListener('keydown', onKeyDown, true);
    document.documentElement.classList.remove('scroll-locked');
  }
  if (entry.previous && entry.previous.isConnected) {
    entry.previous.focus({ preventScroll: true });
  }
}
