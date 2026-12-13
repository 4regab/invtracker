// One tab stop for the Stock flow chart. Left and right arrows (and Home and End) move between the days.
// The day that has focus is the one that gets tabindex 0, so Tab leaves the chart after one stop.

export function init(root) {
  const days = () => [...root.querySelectorAll('[data-flow-day]')];

  root.addEventListener('focusin', (e) => {
    if (!e.target.matches?.('[data-flow-day]')) return;
    for (const d of days()) d.tabIndex = d === e.target ? 0 : -1;
  });

  root.addEventListener('keydown', (e) => {
    const list = days();
    const at = list.indexOf(document.activeElement);
    if (at < 0) return;
    let next;
    if (e.key === 'ArrowRight') next = Math.min(at + 1, list.length - 1);
    else if (e.key === 'ArrowLeft') next = Math.max(at - 1, 0);
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = list.length - 1;
    else return;
    e.preventDefault();
    list[next].focus();
  });
}
