using Microsoft.AspNetCore.Components;
using Microsoft.JSInterop;

namespace InventoryTracker.Components.UI;

public enum SheetSide
{
    /// <summary>Bottom sheet on phones, right-hand drawer from md up.</summary>
    Responsive,
    /// <summary>Left-hand drawer at every width (used for the mobile menu).</summary>
    Left,
}

/// <summary>
/// Shared behaviour for Sheet and ConfirmDialog: controlled Open state, a short exit animation,
/// and a JS focus trap (Esc closes, Tab stays inside, body scroll locked, focus returns on close).
/// Markup must put <c>@ref="Panel"</c> on the dialog element.
/// </summary>
public abstract class OverlayBase : ComponentBase, IAsyncDisposable
{
    private const int ExitMs = 160;

    [Inject] private IJSRuntime Js { get; set; } = default!;

    [Parameter] public bool Open { get; set; }
    [Parameter] public EventCallback<bool> OpenChanged { get; set; }

    protected ElementReference Panel;
    protected bool Closing { get; private set; }
    protected string TitleId { get; } = "ov-" + Guid.NewGuid().ToString("N")[..8];

    private IJSObjectReference? _module;
    private DotNetObjectReference<OverlayBase>? _self;
    private int _trapId;
    private bool _trapped;
    private bool _disposed;

    /// <summary>Plays the exit animation, then tells the parent Open is now false.</summary>
    public async Task CloseAsync()
    {
        if (Closing || !Open) return;
        Closing = true;
        StateHasChanged();
        await Task.Delay(ExitMs);
        Closing = false;
        await OpenChanged.InvokeAsync(false);
    }

    /// <summary>Called from ui.js when Escape is pressed.</summary>
    [JSInvokable]
    public Task RequestClose() => CloseAsync();

    protected override async Task OnAfterRenderAsync(bool firstRender)
    {
        if (_disposed) return;
        if (Open && !_trapped)
        {
            _trapped = true;
            _module ??= await Js.InvokeAsync<IJSObjectReference>("import", "./" + Assets["ui.js"]);
            _self ??= DotNetObjectReference.Create(this);
            _trapId = await _module.InvokeAsync<int>("trap", Panel, _self);
        }
        else if (!Open && _trapped)
        {
            _trapped = false;
            await ReleaseAsync();
        }
    }

    private async Task ReleaseAsync()
    {
        if (_module is null) return;
        try { await _module.InvokeVoidAsync("release", _trapId); }
        catch (JSDisconnectedException) { }
    }

    public async ValueTask DisposeAsync()
    {
        _disposed = true;
        if (_trapped) await ReleaseAsync();
        if (_module is not null)
        {
            try { await _module.DisposeAsync(); }
            catch (JSDisconnectedException) { }
        }
        _self?.Dispose();
        GC.SuppressFinalize(this);
    }
}
