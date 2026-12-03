using System.Runtime.InteropServices;

namespace PastePlus.Native.Windowing;

/// <summary>
/// 系统“选择文件夹”对话框（IFileOpenDialog + FOS_PICKFOLDERS）。
/// 直接按虚表调用 COM，不用 WinRT FolderPicker：后者需要 WinRT 集合封送，与 Native AOT 不兼容；
/// 也不依赖 CsWin32，安装程序以链接源文件的方式共用本文件。调用线程必须是 STA。
/// </summary>
public static unsafe partial class FolderDialog
{
    private static readonly Guid ClsidFileOpenDialog = new("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7");
    private static readonly Guid IidFileOpenDialog = new("D57C7288-D4AD-4768-BE02-9D969532D960");
    private static readonly Guid IidShellItem = new("43826D1E-E718-42EE-BC55-A1E261C37BFE");

    private const uint FosNoChangeDir = 0x8;
    private const uint FosPickFolders = 0x20;
    private const uint FosForceFileSystem = 0x40;
    private const uint FosPathMustExist = 0x800;
    private const uint SigdnFileSysPath = 0x80058000;
    private const int ErrorCancelled = unchecked((int)0x800704C7);

    // IFileDialog 虚表序号（IUnknown 0–2，IModalWindow::Show 3）。
    private const int Show = 3, SetFileTypes = 4, SetOptions = 9, GetOptions = 10, SetFolder = 12, SetTitle = 17, SetOkButtonLabel = 18, GetResult = 20;
    private const uint FosFileMustExist = 0x1000;
    // IShellItem::GetDisplayName。
    private const int GetDisplayName = 5;

    /// <summary>
    /// 系统“打开文件”对话框，只列出 <paramref name="filterSpec"/>（例如 <c>*.png;*.jpg</c>）的文件。
    /// 返回选中的文件路径；用户取消时返回 null。
    /// </summary>
    public static string? ChooseFile(nint owner, string title, string filterName, string filterSpec, string? initialFolder = null) =>
        Pick(owner, title, initialFolder, L("打开", "Open"), FosFileMustExist | FosForceFileSystem | FosPathMustExist | FosNoChangeDir, (filterName, filterSpec));

    /// <summary>返回选中的文件夹路径；用户取消时返回 null。</summary>
    public static string? Choose(nint owner, string title, string? initialFolder, string? okLabel = null) =>
        Pick(owner, title, initialFolder, okLabel ?? L("选择此文件夹", "Select Folder"), FosPickFolders | FosForceFileSystem | FosPathMustExist | FosNoChangeDir, null);

    private static string? Pick(nint owner, string title, string? initialFolder, string okLabel, uint flags, (string Name, string Spec)? filter)
    {
        var clsid = ClsidFileOpenDialog;
        var iid = IidFileOpenDialog;
        Marshal.ThrowExceptionForHR(CoCreateInstance(&clsid, 0, 1 /* CLSCTX_INPROC_SERVER */, &iid, out var dialog));
        try
        {
            var table = *(void***)dialog;
            uint options;
            Check(((delegate* unmanaged<nint, uint*, int>)table[GetOptions])(dialog, &options));
            Check(((delegate* unmanaged<nint, uint, int>)table[SetOptions])(dialog, options | flags));
            if (filter is { } types)
            {
                // COMDLG_FILTERSPEC { pszName, pszSpec }，只有一组。
                fixed (char* name = types.Name)
                fixed (char* spec = types.Spec)
                {
                    var pair = stackalloc nint[2];
                    pair[0] = (nint)name;
                    pair[1] = (nint)spec;
                    Check(((delegate* unmanaged<nint, uint, nint*, int>)table[SetFileTypes])(dialog, 1, pair));
                }
            }
            fixed (char* text = title) Check(((delegate* unmanaged<nint, char*, int>)table[SetTitle])(dialog, text));
            fixed (char* text = okLabel) Check(((delegate* unmanaged<nint, char*, int>)table[SetOkButtonLabel])(dialog, text));
            if (initialFolder is not null && Directory.Exists(initialFolder))
            {
                var shellIid = IidShellItem;
                fixed (char* path = initialFolder)
                {
                    if (SHCreateItemFromParsingName(path, 0, &shellIid, out var folder) >= 0)
                    {
                        ((delegate* unmanaged<nint, nint, int>)table[SetFolder])(dialog, folder);
                        Release(folder);
                    }
                }
            }

            var shown = ((delegate* unmanaged<nint, nint, int>)table[Show])(dialog, owner);
            if (shown == ErrorCancelled) return null;
            Check(shown);

            nint item;
            Check(((delegate* unmanaged<nint, nint*, int>)table[GetResult])(dialog, &item));
            try
            {
                char* name;
                Check(((delegate* unmanaged<nint, uint, char**, int>)(*(void***)item)[GetDisplayName])(item, SigdnFileSysPath, &name));
                try { return new string(name); }
                finally { Marshal.FreeCoTaskMem((nint)name); }
            }
            finally { Release(item); }
        }
        finally { Release(dialog); }
    }

    private static void Check(int result) => Marshal.ThrowExceptionForHR(result);

    private static void Release(nint unknown) => ((delegate* unmanaged<nint, uint>)(*(void***)unknown)[2])(unknown);

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(Guid* clsid, nint outer, uint context, Guid* iid, out nint instance);

    [LibraryImport("shell32.dll")]
    private static partial int SHCreateItemFromParsingName(char* path, nint bindContext, Guid* iid, out nint item);
}
