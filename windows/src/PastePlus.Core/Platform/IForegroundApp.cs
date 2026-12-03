using PastePlus.Core.Records;

namespace PastePlus.Core.Platform;

/// <summary>当前前台应用，用于记录剪贴板内容的来源（对应 mac 的 frontmostApplication）。</summary>
public interface IForegroundApp
{
    /// <summary>前台是 PastePlus 自己或无法识别时返回 null。</summary>
    SourceApp? Current();
}
