// Keyboard and focus for the row actions menu on the Products page.
// Esc and Tab close the menu, the arrow keys move between items, and focus goes back to the button that opened it.

let ref = null;
let menu = null;

function onKeyDown(e) {
  if (!menu || !ref) return;
  if (e.key === 'Escape') {
    e.preventDefault();
    e.stopPropagation();
    ref.invokeMethodAsync('CloseMenu', true);
  } else if (e.key === 'Tab') {
    ref.invokeMethodAsync('CloseMenu', false);
  } else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    e.preventDefault();
    const items = [...menu.querySelectorAll('[role="menuitem"]:not([disabled])')];
    if (items.length === 0) return;
    const at = items.indexOf(document.activeElement);
    const next = e.key === 'ArrowDown' ? (at + 1) % items.length : at <= 0 ? items.length - 1 : at - 1;
    items[next].focus();
  }
}

export function open(menuId, dotnetRef) {
  close(null);
  menu = document.getElementById(menuId);
  ref = dotnetRef;
  window.addEventListener('keydown', onKeyDown, true);
  menu?.querySelector('[role="menuitem"]:not([disabled])')?.focus();
}

export function close(restoreId) {
  window.removeEventListener('keydown', onKeyDown, true);
  menu = null;
  ref = null;
  if (restoreId) document.getElementById(restoreId)?.focus();
}
