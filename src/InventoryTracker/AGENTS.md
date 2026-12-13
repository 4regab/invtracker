# InventoryTracker

| Setting | Value |
|---------|-------|
| **Interactivity Mode** | Server |
| **Interactivity Scope** | Global (`<Routes @rendermode>` in `App.razor`, with prerendering) |

## Rules for this app
- Do not add `@rendermode` to pages. `/login` is the one static page (`[ExcludeFromInteractiveRouting]`) because it sets the sign-in cookie with `HttpContext`.
- Every page needs `@attribute [Authorize]`, except `Login` (`[AllowAnonymous]`) and the public `Error` and `NotFound` pages.
- Data access: inject a repository from `Data/`. No SQL text in C#: repositories call stored procedures (`sp_*`) by name and nothing else (`Db` offers only `Execute*` helpers). 15 of the 16 read procedures read only views; sp_GetAdminForLogin reads Admins directly so no view exposes the password hash. The app login has EXECUTE on procedures only (no SELECT on views or tables).
- The app login (`invtracker_app`, `database\security.sql`) is denied on every table, so a direct table query fails with error 229.
- Catch `AppException` and show `ex.Message`. `AppException.Code` holds the SQL error number: 50001 not found, 50002 duplicate, 50003 not enough stock, 50004 in use, 50005 invalid input, 50006 archived, 50007 stock history is read-only (see `Data/Db.cs`).
- Prerender runs `OnInitializedAsync` twice. Use `[PersistentState] public T? Data { get; set; }` with `Data ??= await LoadAsync()` (see `Dashboard.razor`).
- Events from services (`Launcher.Recorded`, `ToastService.Changed`) arrive off the render thread. Use `async void` + `await InvokeAsync(...)` + `catch` → `DispatchExceptionAsync`, and unsubscribe in `Dispose`.
- Styling: Tailwind default breakpoints only, mobile first. Rebuild with `npm run css` after adding classes. Use `Fmt.Peso(...)` for money.
- Sheets for forms: wrap `sheet-body` and `sheet-footer` divs in one `<EditForm class="flex min-h-0 flex-1 flex-col">`.
