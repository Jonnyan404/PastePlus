using PastePlus.Core.Records;
using PastePlus.Core.Settings;

namespace PastePlus.Core.Platform;

/// <summary>系统剪贴板。由 PastePlus.Native 实现，测试里用假实现替代。</summary>
public interface IClipboard
{
    /// <summary>剪贴板内容变化时触发，可能在任意线程上回调。</summary>
    event EventHandler? Changed;

    /// <summary>
    /// 读取当前内容。遇到以下情况返回 null：敏感内容（密码管理器标记）、
    /// PastePlus 自己刚写入的内容、不支持的格式、超出 <paramref name="limits"/> 字节上限的图片。
    /// 文本或位图在读入内存或解码前就明显超过上限时抛出 <see cref="ClipboardRejectedException"/>，
    /// 避免为必然被拒绝的内容分配大块内存。
    /// </summary>
    Task<ClipboardPayload?> ReadAsync(ClipboardHistoryLimits limits);

    /// <summary>写入文本；写入的内容不会被当成新的历史记录。</summary>
    void WriteText(string text);

    /// <summary>写入 PNG 图片；写入的内容不会被当成新的历史记录。</summary>
    Task WriteImageAsync(byte[] png);
    void WriteFiles(string[] paths) => throw new NotSupportedException("当前剪贴板不支持文件");
}
