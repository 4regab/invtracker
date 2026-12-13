namespace InventoryTracker.Services;

public enum ToastKind { Success, Error, Info }

public sealed record Toast(int Id, ToastKind Kind, string Message);

/// <summary>Scoped per circuit. Call Success/Error/Info from any component; ToastHost shows them.</summary>
public sealed class ToastService
{
    private readonly List<Toast> _items = [];
    private int _nextId;

    /// <summary>Raised on the circuit's thread whenever the list changes. Subscribers must marshal with InvokeAsync.</summary>
    public event Action? Changed;

    public IReadOnlyList<Toast> Items => _items;

    public void Success(string message) => Show(ToastKind.Success, message);
    public void Error(string message) => Show(ToastKind.Error, message, 8000);
    public void Info(string message) => Show(ToastKind.Info, message);

    public void Dismiss(int id)
    {
        if (_items.RemoveAll(t => t.Id == id) > 0) Changed?.Invoke();
    }

    private void Show(ToastKind kind, string message, int visibleMs = 5000)
    {
        var toast = new Toast(++_nextId, kind, message);
        _items.Add(toast);
        Changed?.Invoke();
        _ = DismissLaterAsync(toast.Id, visibleMs);
    }

    private async Task DismissLaterAsync(int id, int delayMs)
    {
        await Task.Delay(delayMs);
        Dismiss(id);
    }
}
