using System.Text;

namespace PastePlus.Core.Diagnostics;

/// <summary>
/// 极简诊断日志：按天写到 Logs\pasteplus-yyyyMMdd.log，保留最近 7 天。
/// 只记录事件和错误，不记录剪贴板内容。
/// </summary>
public static class Log
{
    private static readonly Lock Gate = new();
    private static string? _directory;

    public static string? Directory => _directory;

    public static void Initialize(string directory)
    {
        try
        {
            System.IO.Directory.CreateDirectory(directory);
            _directory = directory;
            foreach (var file in new DirectoryInfo(directory).GetFiles("pasteplus-*.log"))
            {
                if (file.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-7))
                {
                    try { file.Delete(); }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
    }

    public static void Info(string message) => Write("INFO", message);

    public static void Warn(string message) => Write("WARN", message);

    public static void Error(string message, Exception? error = null) =>
        Write("ERROR", error is null ? message : $"{message}: {error}");

    private static void Write(string level, string message)
    {
        if (_directory is null) return;
        var now = DateTime.Now;
        var line = $"{now:yyyy-MM-dd HH:mm:ss.fff} [{level}] {message}{Environment.NewLine}";
        try
        {
            lock (Gate)
            {
                File.AppendAllText(Path.Combine(_directory, $"pasteplus-{now:yyyyMMdd}.log"), line, Encoding.UTF8);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // 写日志失败不能影响主流程。
        }
    }
}
