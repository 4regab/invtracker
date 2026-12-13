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

export function scrollToOption(id) {
  document.getElementById(id)?.scrollIntoView({ block: 'nearest' });
}
