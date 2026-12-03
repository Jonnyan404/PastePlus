#!/bin/bash
set -euo pipefail

# 在临时副本中附加回归入口，直接测试控制器私有事件链，不给生产代码增加测试接口。
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
# 定向链接使用原生构建的模块和对象目录，避免工具链默认布局变化。
swift build --build-system native --product PastePlus
task_bin="$(swift build --build-system native --show-bin-path)"
task_dir="$(mktemp -d /tmp/pasteplus-events.XXXXXX)"
trap 'rm -rf "$task_dir"' EXIT
cat Sources/PastePlus/ScreenshotCaptureController.swift Scripts/check-screenshot-events.swift > "$task_dir/ScreenshotCaptureController.swift"
task_sources=()
for source in Sources/PastePlus/*.swift; do
    case "$source" in */main.swift|*/ScreenshotCaptureController.swift) continue ;; esac
    task_sources+=("$source")
done
# 与 swift build 的 debug 配置一致（Package.swift 在 debug 下定义 PASTEPLUS_DEBUG_TOOLS），否则和其余对象文件对不上。
swiftc -frontend -c -parse-as-library -swift-version 6 -module-name PastePlus -D PASTEPLUS_DEBUG_TOOLS \
    -target "$(uname -m)-apple-macosx14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" -I "$task_bin/Modules" -F "$task_bin" \
    -plugin-path "$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/usr/lib/swift/host/plugins" \
    -primary-file "$task_dir/ScreenshotCaptureController.swift" "${task_sources[@]}" -o "$task_dir/check.o"
task_objects=()
while IFS= read -r object; do
    case "$object" in */main.swift.o|*/ScreenshotCaptureController.swift.o) continue ;; esac
    task_objects+=("$object")
done < "$task_bin/PastePlus.product/Objects.LinkFileList"
swiftc "$task_dir/check.o" "${task_objects[@]}" -F "$task_bin" -framework Sparkle \
    -Xlinker -rpath -Xlinker "$task_bin" -o "$task_dir/check"
"$task_dir/check"
