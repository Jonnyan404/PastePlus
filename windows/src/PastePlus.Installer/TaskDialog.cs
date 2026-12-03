using System.Runtime.InteropServices;

namespace PastePlus.Installer;

/// <summary>系统任务对话框（TaskDialogIndirect），按钮显示为命令链接。commctrl.h 里这些结构按 1 字节对齐。</summary>
internal static unsafe partial class TaskDialog
{
    public const int Cancelled = 2; // IDCANCEL

    private const int AllowCancellation = 0x0008;
    private const int UseCommandLinks = 0x0010;
    private const int UseIconMain = 0x0002;
    private const int CancelButton = 0x0008;

    public sealed record Button(int Id, string Text);

    /// <summary>显示对话框，返回被点的按钮 Id；关闭窗口或点取消时返回 <see cref="Cancelled"/>。</summary>
    public static int Show(string title, string instruction, string content, string? footer, IReadOnlyList<Button> buttons, int defaultButton)
    {
        var strings = new List<nint>();
        nint Text(string? value)
        {
            if (value is null) return 0;
            var pointer = Marshal.StringToHGlobalUni(value);
            strings.Add(pointer);
            return pointer;
        }

        var native = (TaskDialogButton*)NativeMemory.Alloc((nuint)buttons.Count, (nuint)sizeof(TaskDialogButton));
        try
        {
            for (var i = 0; i < buttons.Count; i++) native[i] = new TaskDialogButton { Id = buttons[i].Id, Text = Text(buttons[i].Text) };
            var icon = LoadIconW(GetModuleHandleW(0), 32512); // 程序图标（.NET 把 ApplicationIcon 写成资源 32512）
            var config = new TaskDialogConfig
            {
                Size = (uint)sizeof(TaskDialogConfig),
                Flags = AllowCancellation | UseCommandLinks | (icon != 0 ? UseIconMain : 0),
                CommonButtons = CancelButton,
                WindowTitle = Text(title),
                MainIcon = icon,
                MainInstruction = Text(instruction),
                Content = Text(content),
                ButtonCount = (uint)buttons.Count,
                Buttons = native,
                DefaultButton = defaultButton,
                Footer = Text(footer),
            };
            int pressed;
            Marshal.ThrowExceptionForHR(TaskDialogIndirect(&config, &pressed, null, null));
            return pressed;
        }
        finally
        {
            NativeMemory.Free(native);
            foreach (var pointer in strings) Marshal.FreeHGlobal(pointer);
        }
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct TaskDialogButton
    {
        public int Id;
        public nint Text;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct TaskDialogConfig
    {
        public uint Size;
        public nint Parent;
        public nint Instance;
        public int Flags;
        public int CommonButtons;
        public nint WindowTitle;
        public nint MainIcon;
        public nint MainInstruction;
        public nint Content;
        public uint ButtonCount;
        public TaskDialogButton* Buttons;
        public int DefaultButton;
        public uint RadioButtonCount;
        public nint RadioButtons;
        public int DefaultRadioButton;
        public nint VerificationText;
        public nint ExpandedInformation;
        public nint ExpandedControlText;
        public nint CollapsedControlText;
        public nint FooterIcon;
        public nint Footer;
        public nint Callback;
        public nint CallbackData;
        public uint Width;
    }

    [LibraryImport("comctl32.dll")]
    private static partial int TaskDialogIndirect(TaskDialogConfig* config, int* button, int* radioButton, int* verificationChecked);

    [LibraryImport("user32.dll")]
    private static partial nint LoadIconW(nint instance, nint name);

    [LibraryImport("kernel32.dll")]
    private static partial nint GetModuleHandleW(nint name);
}
