using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Core.Services;

/// <summary>设置的读取与保存。保存时会按新的历史预算清理，并通知界面刷新。</summary>
public sealed class SettingsService
{
    private readonly HistoryStore _store;
    private readonly Lock _gate = new();
    private volatile AppSettings _current;

    public SettingsService(HistoryStore store)
    {
        _store = store;
        _current = store.LoadSettings();
    }

    public AppSettings Current => _current;

    /// <summary>设置变化后触发，参数为新设置。</summary>
    public event EventHandler<AppSettings>? Changed;

    public CleanupResult Update(Func<AppSettings, AppSettings> change)
    {
        CleanupResult result;
        AppSettings next;
        lock (_gate)
        {
            var current = _current;
            next = change(current).NormalizeHistoryTabs();
            if (next == current) return CleanupResult.None;

            result = _store.SaveSettings(next);
            _current = next;
        }
        Changed?.Invoke(this, next);
        return result;
    }
}
