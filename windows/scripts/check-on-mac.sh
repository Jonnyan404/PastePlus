#!/usr/bin/env bash
# 在 macOS 上做的检查：跑全部单元测试，并对整个解决方案（含 WinUI 界面层）做 C# 编译检查。
# MediaChecks（CI 上的媒体检查工具）不在解决方案里，单独编译一次，接口改动时不会漏掉它。
# 只能证明代码能编译、核心逻辑正确；运行效果必须在 Windows 上验证。
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
dotnet test tests/PastePlus.Tests
dotnet build PastePlus.Windows.sln
dotnet build tools/PastePlus.MediaChecks -p:EnableWindowsTargeting=true
