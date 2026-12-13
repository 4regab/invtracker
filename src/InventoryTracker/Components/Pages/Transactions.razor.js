// Brings the results back into view after the user pages forward or back.
export function scrollToResults(id) {
  document.getElementById(id)?.scrollIntoView({ block: 'start' });
}
