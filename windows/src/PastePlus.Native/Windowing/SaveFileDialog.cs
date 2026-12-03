using System.ComponentModel;
using System.Runtime.InteropServices;

namespace PastePlus.Native.Windowing;

/// <summary>传统系统保存框不需要 WinRT 集合封送，兼容当前 Native AOT。</summary>
public static partial class SaveFileDialog
{
    public static string? Choose(nint owner, string extension, string title, string? initialDirectory = null)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(extension);
        ArgumentNullException.ThrowIfNull(title);
        if (extension.Length > 32 || extension.IndexOfAny(['\0', '\\', '/', ':', '*', '?', '"', '<', '>', '|', ';']) >= 0)
            throw new ArgumentException("文件扩展名无效", nameof(extension));

        nint buffer = 0, filter = 0, suffix = 0, caption = 0, initialDir = 0;
        try
        {
            buffer = Marshal.AllocHGlobal(65536);
            unsafe { NativeMemory.Clear((void*)buffer, 65536); }
            filter = Marshal.StringToHGlobalUni($"{extension.ToUpperInvariant()} {L("文件", "File")}\0*.{extension}\0\0");
            suffix = Marshal.StringToHGlobalUni(extension);
            caption = Marshal.StringToHGlobalUni(title);
            if (!string.IsNullOrWhiteSpace(initialDirectory) && Directory.Exists(initialDirectory))
                initialDir = Marshal.StringToHGlobalUni(initialDirectory);
            var filename = System.Text.Encoding.Unicode.GetBytes($"PastePlus-{DateTime.Now:yyyyMMdd-HHmmss}.{extension}\0");
            if (filename.Length > 65536) throw new ArgumentException("默认文件名过长", nameof(extension));
            Marshal.Copy(filename, 0, buffer, filename.Length);
            var data = new OpenFileName { Size = Marshal.SizeOf<OpenFileName>(), Owner = owner, Filter = filter, FilterIndex = 1, File = buffer, MaxFile = 32768, InitialDirectory = initialDir, Title = caption, DefaultExtension = suffix, Flags = 0x00080000 | 0x00000002 | 0x00000800 | 0x00000008 };
            if (GetSaveFileName(ref data)) return Marshal.PtrToStringUni(buffer);
            var error = CommDlgExtendedError();
            if (error != 0) throw new InvalidOperationException($"保存文件对话框失败（0x{error:X}）");
            return null;
        }
        finally
        {
            if (buffer != 0) Marshal.FreeHGlobal(buffer);
            if (filter != 0) Marshal.FreeHGlobal(filter);
            if (suffix != 0) Marshal.FreeHGlobal(suffix);
            if (caption != 0) Marshal.FreeHGlobal(caption);
            if (initialDir != 0) Marshal.FreeHGlobal(initialDir);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct OpenFileName
    {
        public int Size; public nint Owner, Instance, Filter, CustomFilter; public int MaxCustomFilter, FilterIndex;
        public nint File; public int MaxFile; public nint FileTitle; public int MaxFileTitle; public nint InitialDirectory, Title;
        public uint Flags; public ushort FileOffset, FileExtension; public nint DefaultExtension, CustomData, Hook, TemplateName, Reserved; public uint ReservedValue, FlagsEx;
    }
    [LibraryImport("comdlg32.dll", EntryPoint = "GetSaveFileNameW")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetSaveFileName(ref OpenFileName value);
    [LibraryImport("comdlg32.dll")] private static partial uint CommDlgExtendedError();
}
