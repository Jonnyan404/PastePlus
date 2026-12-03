namespace PastePlus.Core.Platform;

/// <summary>窗口句柄（Win32 HWND）。Core 不关心具体含义，只负责传递。</summary>
public readonly record struct WindowHandle(nint Value)
{
    public bool IsEmpty => Value == 0;
}

public enum PasteOutcome
{
    Pasted,
    /// <summary>没能切回目标窗口，或目标权限更高（例如以管理员身份运行），内容已在剪贴板里。</summary>
    CopiedOnly,
}

/// <summary>前台窗口与模拟粘贴。</summary>
public interface IPasteTarget
{
    /// <summary>记下当前前台窗口，作为之后粘贴的目标。</summary>
    WindowHandle CaptureForeground();

    /// <summary>切回目标窗口并发送 Ctrl+V。</summary>
    Task<PasteOutcome> PasteIntoAsync(WindowHandle target);
}
