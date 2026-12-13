# InventoryTracker

| Setting | Value |
|---------|-------|
| **Interactivity Mode** | Server |
| **Interactivity Scope** | Global (`<Routes @rendermode>` in `App.razor`, with prerendering) |

## Rules for this app
- Do not add `@rendermode` to pages. `/login` is the one static page (`[ExcludeFromInteractiveRouting]`) because it sets the sign-in cookie with `HttpContext`.
- Every page needs `@attribute [Authorize]`. Only `Login` is `[AllowAnonymous]`.
- Data access: inject a repository from `Data/`. Never write SQL in components. Repositories read `vw_*` views and call `sp_*` procedures. Catch `AppException` and show `ex.Message`.
- Prerender runs `OnInitializedAsync` twice. Use `[PersistentState] public T? Data { get; set; }` with `Data ??= await LoadAsync()` (see `Dashboard.razor`).
- Events from services (`Launcher.Recorded`, `ToastService.Changed`) arrive off the render thread. Use `async void` + `await InvokeAsync(...)` + `catch` → `DispatchExceptionAsync`, and unsubscribe in `Dispose`.
- Styling: Tailwind default breakpoints only, mobile first. Rebuild with `npm run css` after adding classes. Use `Fmt.Peso(...)` for money.
- Sheets for forms: wrap `sheet-body` and `sheet-footer` divs in one `<EditForm class="flex min-h-0 flex-1 flex-col">`.
