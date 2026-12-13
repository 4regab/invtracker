// Small helpers for plain HTML forms (the sign-in page has no interactive circuit).
//   <form data-submit-loading> : the submit button shows a spinner and "data-loading-text" while the page posts.
//   <button data-demo-fill data-email="..." data-password="..."> : fills #email and #password.

document.addEventListener('submit', (e) => {
  const form = e.target;
  if (!(form instanceof HTMLFormElement) || !form.hasAttribute('data-submit-loading')) return;
  const button = form.querySelector('button[type="submit"]');
  if (!button) return;
  if (button.getAttribute('aria-busy') === 'true') {
    e.preventDefault(); // second click while posting
    return;
  }
  button.setAttribute('aria-busy', 'true');
  const label = button.querySelector('.btn-label');
  if (label && label.dataset.loadingText) {
    label.dataset.idleText = label.textContent;
    label.textContent = label.dataset.loadingText;
  }
});

// Coming back with the Back button restores the page from cache with the button still busy.
window.addEventListener('pageshow', (e) => {
  if (!e.persisted) return;
  for (const button of document.querySelectorAll('form[data-submit-loading] button[aria-busy="true"]')) {
    button.removeAttribute('aria-busy');
    const label = button.querySelector('.btn-label');
    if (label && label.dataset.idleText) label.textContent = label.dataset.idleText;
  }
});

document.addEventListener('click', (e) => {
  const button = e.target instanceof Element ? e.target.closest('[data-demo-fill]') : null;
  if (!button) return;
  const email = document.getElementById('email');
  const password = document.getElementById('password');
  if (email) email.value = button.dataset.email ?? '';
  if (password) password.value = button.dataset.password ?? '';
  (password ?? email)?.focus();
});
