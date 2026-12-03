#!/usr/bin/env python3
from __future__ import annotations
"""
Drives the signed debug build (`Scripts/build-app.sh --debug-tools` -> dist/PastePlus Debug.app)
via `pasteplus-cli` over its local Unix Domain Socket control plane and captures 18 real,
Retina-crisp L2 screenshots using macOS ScreenCaptureKit (`SCScreenshotManager`) window whitelisting.

NEVER touches ~/Library/Application Support/PastePlus or /Applications/PastePlus.app: the release
build has no control plane, and the debug build refuses data directories that overlap production data.
The debug build needs its own Screen Recording permission (bundle ID local.pasteplus.debug).
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from PIL import Image


def run_cli(cli_path: Path, data_dir: Path, method: str, params: dict | None = None) -> dict:
    cmd = [str(cli_path), "--data-dir", str(data_dir), "rpc", method]
    if params is not None:
        cmd.append(json.dumps(params, ensure_ascii=False))
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"pasteplus-cli {method} failed (rc={proc.returncode}):\nstdout={proc.stdout}\nstderr={proc.stderr}"
        )
    data = json.loads(proc.stdout.strip())
    if data.get("error"):
        raise RuntimeError(f"RPC {method} error: {data['error']}")
    return data.get("result") or {}


def wait_for_control_plane(cli_bin: Path, data_dir: Path, timeout: float = 20.0) -> dict:
    sock = data_dir / "run" / "control.sock"
    tok = data_dir / "run" / "control.token"
    deadline = time.time() + timeout
    last_error = ""
    while time.time() < deadline:
        if sock.exists() and tok.exists() and tok.stat().st_size > 10:
            try:
                return run_cli(cli_bin, data_dir, "state.dump")
            except RuntimeError as exc:
                last_error = str(exc)
        time.sleep(0.25)
    log = data_dir / "Logs" / "app.log"
    tail = ""
    if log.exists():
        tail = "\n".join(log.read_text(encoding="utf-8", errors="replace").splitlines()[-15:])
    raise RuntimeError(
        f"Timed out waiting for control plane at {sock}.\n"
        "The data directory must be new/empty or previously created by PastePlus Debug, must not overlap "
        "the production data directory, and its run/control.sock path must stay under 104 bytes.\n"
        "See Console.app (search 'PastePlus debug') for the launch error.\n"
        f"Last probe error:\n{last_error}\n"
        f"Last log lines:\n{tail}"
    )


def wait_ui(seconds: float = 0.65) -> None:
    time.sleep(seconds)


def compose_side_by_side(left_path: Path, right_path: Path, out_path: Path, target_width: int = 1280, target_height: int | None = None, bg_rgb=(241, 244, 250)) -> tuple[int, int]:
    """Places two genuine single-window transparent PNGs side-by-side with zero overlap."""
    left = Image.open(left_path).convert("RGBA")
    right = Image.open(right_path).convert("RGBA")
    pad = 44
    gap = 28

    if target_height is not None:
        canvas_w, canvas_h = target_width, target_height
        avail_w = canvas_w - pad * 2 - gap
        avail_h = canvas_h - pad * 2
        # Scale both proportionally so combined width fits avail_w and heights fit avail_h.
        scale_h = min(avail_h / left.height, avail_h / right.height)
        scale_w = avail_w / (left.width + right.width)
        scale = min(scale_h, scale_w)
    else:
        canvas_w = target_width
        avail_w = canvas_w - pad * 2 - gap
        # Normalize heights to match, then scale to fit width.
        norm_h = min(left.height, right.height)
        lw_norm = left.width * (norm_h / left.height)
        rw_norm = right.width * (norm_h / right.height)
        scale_total = avail_w / (lw_norm + rw_norm)
        l_w, l_h = max(1, int(round(lw_norm * scale_total))), max(1, int(round(norm_h * scale_total)))
        r_w, r_h = max(1, int(round(rw_norm * scale_total))), max(1, int(round(norm_h * scale_total)))
        canvas_h = max(l_h, r_h) + pad * 2
        canvas = Image.new("RGBA", (canvas_w, canvas_h), (*bg_rgb, 255))
        l_res = left.resize((l_w, l_h), Image.Resampling.LANCZOS)
        r_res = right.resize((r_w, r_h), Image.Resampling.LANCZOS)
        canvas.alpha_composite(l_res, (pad, (canvas_h - l_h) // 2))
        canvas.alpha_composite(r_res, (pad + l_w + gap, (canvas_h - r_h) // 2))
        canvas.convert("RGB").save(out_path, "PNG")
        return canvas_w, canvas_h

    l_w, l_h = max(1, int(round(left.width * scale))), max(1, int(round(left.height * scale)))
    r_w, r_h = max(1, int(round(right.width * scale))), max(1, int(round(right.height * scale)))
    total_w = l_w + gap + r_w
    start_x = (canvas_w - total_w) // 2
    canvas = Image.new("RGBA", (canvas_w, canvas_h), (*bg_rgb, 255))
    l_res = left.resize((l_w, l_h), Image.Resampling.LANCZOS)
    r_res = right.resize((r_w, r_h), Image.Resampling.LANCZOS)
    canvas.alpha_composite(l_res, (start_x, (canvas_h - l_h) // 2))
    canvas.alpha_composite(r_res, (start_x + l_w + gap, (canvas_h - r_h) // 2))
    canvas.convert("RGB").save(out_path, "PNG")
    return canvas_w, canvas_h


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="Path to dist/PastePlus Debug.app (or its MacOS/PastePlus executable)")
    parser.add_argument("--cli", required=True, help="Path to pasteplus-cli executable (dist/pasteplus-cli)")
    # 用每个用户自己的临时目录，不用多人共享的 /tmp。
    parser.add_argument(
        "--data-dir",
        default=os.path.join(tempfile.gettempdir(), "pasteplus-capture"),
        help="Isolated data directory (new/empty, or created earlier by PastePlus Debug)",
    )
    parser.add_argument("--out", required=True, help="Output directory for 18 PNGs + manifest.json")
    parser.add_argument(
        "--lang",
        choices=["zh-Hans", "en"],
        default="zh-Hans",
        help="Demo seed & UI language for captured screenshots (default: zh-Hans)",
    )
    args = parser.parse_args()

    is_english = args.lang == "en"
    seed_profile = "showcase-en" if is_english else "showcase"
    featured_folder_name = "Release Assets" if is_english else "公众号配图"
    pin_url = "https://pasteplus.akang.store/en" if is_english else "https://pasteplus.akang.store"
    pin_text = (
        "Launch week schedule: finalize QA and notarization on Wednesday, refresh English docs & screenshots on Thursday, push release on Friday."
        if is_english
        else "本周发布安排：周三完成体验走查与公证打包，周四更新使用教程和配图，周五推送自动更新。"
    )

    def cap(zh: str, en: str) -> str:
        return en if is_english else zh

    app_bin = Path(args.app).resolve()
    cli_bin = Path(args.cli).resolve()
    data_dir = Path(args.data_dir).resolve()
    out_dir = Path(args.out).resolve()
    sock_path = data_dir / "run" / "control.sock"
    if len(str(sock_path).encode("utf-8")) >= 104:
        raise RuntimeError(
            f"Control socket path is too long (>= 104 bytes): {sock_path}. Pass a shorter --data-dir."
        )
    # 拼图用的中间文件放在数据目录之外：数据目录在首次启动前必须是空的，重置时也会被清空。
    tmp_dir = Path(tempfile.mkdtemp(prefix="pasteplus-capture-parts-"))
    out_dir.mkdir(parents=True, exist_ok=True)

    # Launch isolated PastePlus Debug.app via LaunchServices (`open -n`) so macOS TCC attributes
    # Screen Recording & Accessibility to the Developer ID signed `local.pasteplus.debug` bundle.
    app_bundle = app_bin
    if app_bundle.name == "PastePlus" and app_bundle.parent.name == "MacOS":
        app_bundle = app_bundle.parent.parent.parent
    launch_cmd = [
        "open", "-n", str(app_bundle), "--args",
        "--data-dir", str(data_dir),
        "--instance-id", "docs-capture",
        "--no-hotkeys",
        "--no-clipboard-monitor",
        "--no-updates",
        "--no-status-item",
        "--demo-seed", seed_profile,
        "--reset-seed",
        "--control-plane",
        "--allow-self-snap",
    ]
    subprocess.run(launch_cmd, check=True)

    manifest_entries = []

    def record(filename: str, caption: str) -> None:
        p = out_dir / filename
        with Image.open(p) as im:
            w, h = im.size
        manifest_entries.append({
            "filename": filename,
            "width": w,
            "height": h,
            "sizeBytes": p.stat().st_size,
            "caption": caption,
        })
        print(f"  [OK] {filename}: {w}x{h} ({p.stat().st_size} bytes)", flush=True)

    try:
        state = wait_for_control_plane(cli_bin, data_dir)
        if not state.get("screenCaptureGranted"):
            raise RuntimeError("screenCaptureGranted is FALSE on signed PastePlus instance!")

        # Pick the Retina screen coordinates from state.dump.
        screens = state.get("screens", [])
        retina = max(screens, key=lambda s: s.get("scale", 1.0))
        vf = retina["visibleFrame"]
        sf = retina["frame"]
        rx, ry, rw, rh = vf["x"], vf["y"], vf["width"], vf["height"]
        print(f"Target Retina screen: {retina['name']} scale={retina['scale']} visible={rw}x{rh} @ ({rx},{ry})", flush=True)

        # Compute exact 16:10 canvas inside Retina visible frame.
        canvas_w = rw
        canvas_h = min(rh, round(rw * 10.0 / 16.0))
        canvas_rect = {"x": rx, "y": ry, "width": canvas_w, "height": canvas_h}

        def reset_scene(theme: str = "paper", style: str = "cards", placement: str = "bottom") -> None:
            run_cli(cli_bin, data_dir, "screenshot.dismiss")
            run_cli(cli_bin, data_dir, "pin.clear")
            run_cli(cli_bin, data_dir, "panel.hide", {"panel": "all"})
            run_cli(cli_bin, data_dir, "settings.patch", {
                "theme": theme,
                "language": args.lang,
                "historyPanelStyle": style,
                "historyPanelPlacement": placement,
                "autoHideEnabled": False,
            })
            wait_ui(0.35)

        def show_bg(preset: str = "light") -> None:
            run_cli(cli_bin, data_dir, "backdrop.show", {
                "screen": "retina",
                "preset": preset,
                "width": canvas_w,
                "height": canvas_h,
            })
            wait_ui(0.25)

        # ------------------------------------------------------------------
        # 1. app-preview-1-history.png (1280x800, real 245pt bottom bar + clean pinned showcase)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        show_bg("light")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "history",
            "screen": "retina",
            "autoHide": False,
            "filter": "all",
            "multiSelect": False,
            "closeFolder": True,
        })
        # Also show a crisp real Settings/Overview or clean open FolderGridPopover?
        # Even better: keep the bottom 245pt bar clean and float a real pinned reference card above left + open todo card or pure real bar + folder popover!
        # Let's show the real 245pt bottom history bar + real pin card of demo-card-analytics above it for rich 16:10 framing.
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "imagePath": str(data_dir / "Images" / "demo-card-analytics.png"),
            "width": 520,
            "height": 330,
            "x": rx + canvas_w * 0.34,
            "y": ry + canvas_h * 0.62,
        })
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "imagePath": str(data_dir / "Images" / "demo-card-palette.png"),
            "width": 440,
            "height": 280,
            "x": rx + canvas_w * 0.72,
            "y": ry + canvas_h * 0.60,
        })
        wait_ui(0.7)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": canvas_rect,
            "outputWidth": 1280,
            "outputHeight": 800,
            "out": str(out_dir / "app-preview-1-history.png"),
        })
        record(
            "app-preview-1-history.png",
            cap(
                "剪贴板历史标准卡片栏（真实 245pt 高度，含文本/图片/链接/文件/色卡与贴图对照）",
                "Standard clipboard history card bar (245pt height with text, images, links, files, color swatch & pinned reference cards)",
            ),
        )

        # ------------------------------------------------------------------
        # 2. guide-02-history-bar.png (real 245pt bottom bar in multi-select mode, tight crop)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "pin.clear")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "history",
            "screen": "retina",
            "autoHide": False,
            "filter": "all",
            "multiSelect": True,
            "multiSelectCount": 2,
            "closeFolder": True,
        })
        wait_ui(0.7)
        bar_crop = {"x": rx, "y": ry, "width": canvas_w, "height": 325}
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": bar_crop,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-02-history-bar.png"),
        })
        record(
            "guide-02-history-bar.png",
            cap(
                "底部标准卡片栏（真实 245pt 高度、多选操作条、文件与图文卡片）",
                "Bottom card bar (245pt height, multi-select toolbar, file & media cards)",
            ),
        )

        # ------------------------------------------------------------------
        # 3. guide-03-folders.png (real 245pt history bar on favorites + open FolderGridPopover)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "history",
            "screen": "retina",
            "autoHide": False,
            "filter": "favorites",
            "multiSelect": False,
            "openFolderName": featured_folder_name,
        })
        wait_ui(1.0)
        folder_crop = {"x": rx, "y": ry, "width": canvas_w, "height": 680}
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": folder_crop,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-03-folders.png"),
        })
        record(
            "guide-03-folders.png",
            cap(
                "收藏夹卡片、展开网格浮层与顶部收集模式胶囊",
                "Favorite folder cards, expanded grid popover, and active collecting-mode pill",
            ),
        )

        # ------------------------------------------------------------------
        # 4. app-preview-2-styles.png & guide-02-panel-styles.png (real clothesline + real cursor dropdown)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="clothesline", placement="top")
        top_canvas_rect = {"x": rx, "y": ry + (rh - canvas_h), "width": canvas_w, "height": canvas_h}
        run_cli(cli_bin, data_dir, "backdrop.show", {
            "screen": "retina",
            "preset": "light",
            "width": rw,
            "height": rh,
        })
        wait_ui(0.25)
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "history",
            "screen": "retina",
            "autoHide": False,
            "filter": "all",
            "multiSelect": False,
        })
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "dropdown",
            "screen": "retina",
            "autoHide": False,
            "tab": "favorites",
            "x": rx + canvas_w - 400,
            "y": ry + rh - 340,
        })
        wait_ui(0.9)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": top_canvas_rect,
            "outputWidth": 1280,
            "outputHeight": 800,
            "out": str(out_dir / "app-preview-2-styles.png"),
        })
        record("app-preview-2-styles.png", cap("晾衣架可拖拽形态 + 跟随光标/菜单栏紧凑面板", "Draggable clothesline strip + compact cursor/menu bar panel"))
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": top_canvas_rect,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-02-panel-styles.png"),
        })
        record("guide-02-panel-styles.png", cap("晾衣架挂绳形态与跟随光标面板对比", "Clothesline strip and cursor-following panel side by side"))

        # ------------------------------------------------------------------
        # 5. app-preview-3-capture.png & guide-04-annotate.png (real ScreenshotOverlayView)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "screenshot.demo", {"screen": "retina", "mode": "annotate"})
        wait_ui(0.9)
        screen_16x10 = {"x": sf["x"], "y": sf["y"] + (sf["height"] - round(sf["width"] * 10.0 / 16.0)) / 2, "width": sf["width"], "height": round(sf["width"] * 10.0 / 16.0)}
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "cropRect": screen_16x10,
            "outputWidth": 1280,
            "outputHeight": 800,
            "out": str(out_dir / "app-preview-3-capture.png"),
        })
        record("app-preview-3-capture.png", cap("区域截图标注工作台（共享序号、弧度箭头、虚线/波浪线、圆角与阴影）", "Region screenshot annotation studio (shared step numbers, curved arrows, dashed/wavy lines, corners & shadow)"))
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "cropRect": screen_16x10,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-04-annotate.png"),
        })
        record("guide-04-annotate.png", cap("截图标注工作台（共享序号气泡、弧度箭头、波浪线、色盘、圆角与阴影）", "Screenshot annotation overlay (step badges, curved arrows, wavy stroke, palette, corners & shadow)"))

        # ------------------------------------------------------------------
        # 6. guide-04-long-capture.png (real long-capture HUD + stitched preview)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "screenshot.demo", {"screen": "retina", "mode": "longCapture"})
        wait_ui(0.9)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "cropRect": screen_16x10,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-04-long-capture.png"),
        })
        record("guide-04-long-capture.png", cap("长截图工具条与拼接结果预览", "Scrolling capture HUD and live stitched preview"))

        # ------------------------------------------------------------------
        # 7. guide-05-ocr-color.png (real VisionKit OCR + translation)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "screenshot.demo", {"screen": "retina", "mode": "ocr"})
        wait_ui(1.2)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "cropRect": screen_16x10,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-05-ocr-color.png"),
        })
        record("guide-05-ocr-color.png", cap("截图文字识别（OCR）与全文英译中结果面板", "Screenshot OCR text recognition and full-text translation panel"))

        # ------------------------------------------------------------------
        # 8. guide-07-recording.png (real RecordSettingsPanelView with toggles genuinely ON!)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "screenshot.dismiss")
        run_cli(cli_bin, data_dir, "settings.patch", {
            "recordingFormat": "mp4",
            "recordingFrameRate": 60,
            "recordingDurationSeconds": 30,
            "recordingShowCursor": True,
            "recordingShowClickEffects": True,
            "recordingShowKeystrokes": True,
            "recordingSystemAudioEnabled": True,
            "recordingMicrophoneEnabled": True,
            "recordingAutoZoomEnabled": True,
            "recordingAutoZoomLens": "standard",
            "recordingAutoZoomSensitivity": "normal",
        })
        wait_ui(0.3)
        run_cli(cli_bin, data_dir, "screenshot.demo", {"screen": "retina", "mode": "recordPopover"})
        wait_ui(0.9)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "cropRect": screen_16x10,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-07-recording.png"),
        })
        record("guide-07-recording.png", cap("区域录屏设置面板（MP4 60fps、系统声音与麦克风、自动运镜已开启）", "Region screen recording popover (MP4 60fps, system audio & mic, auto-zoom enabled)"))

        # ------------------------------------------------------------------
        # 9. guide-06-pin.png (real ScreenshotPinBoard windows — ZERO fake pills!)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        show_bg("light")
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "imagePath": str(data_dir / "Images" / "demo-card-analytics.png"),
            "width": 520,
            "height": 330,
            "x": rx + canvas_w * 0.30,
            "y": ry + canvas_h * 0.62,
        })
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "imagePath": str(data_dir / "Images" / "demo-card-palette.png"),
            "width": 500,
            "height": 318,
            "x": rx + canvas_w * 0.72,
            "y": ry + canvas_h * 0.64,
        })
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "text": pin_url,
            "x": rx + canvas_w * 0.28,
            "y": ry + canvas_h * 0.24,
        })
        run_cli(cli_bin, data_dir, "pin.create", {
            "screen": "retina",
            "text": pin_text,
            "x": rx + canvas_w * 0.68,
            "y": ry + canvas_h * 0.24,
        })
        wait_ui(0.7)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": canvas_rect,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-06-pin.png"),
        })
        record("guide-06-pin.png", cap("屏幕贴图多图对照（真实图片钉图 + 历史文本/链接卡片钉图）", "Floating pin-to-screen cards (image pins + text and link reference cards)"))

        # ------------------------------------------------------------------
        # 10. guide-09-collage.png & app-preview-4-toolkit.png (real CollagePanelView)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        show_bg("light")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "collage",
            "screen": "retina",
            "width": 1120,
            "height": 720,
            "aspect": "1x1",
            "template": "1x1-grid-2x2",
            "autoFill": True,
        })
        wait_ui(1.0)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": canvas_rect,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-09-collage.png"),
        })
        record("guide-09-collage.png", cap("新版拼图工作台（比例切换、10 种版式缩略图、一键填充与风格预设）", "Collage studio (aspect ratios, 10 layout templates, auto-fill & style presets)"))

        # ------------------------------------------------------------------
        # 11. guide-08-todo-qr.png (real TodoPanelView: todos + qrCodes side-by-side)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "todo",
            "screen": "retina",
            "autoHide": False,
            "tab": "todos",
        })
        wait_ui(0.7)
        todo_part = tmp_dir / "todo-tab.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(todo_part),
        })
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "todo",
            "screen": "retina",
            "autoHide": False,
            "tab": "qrcodes",
        })
        wait_ui(0.7)
        qr_part = tmp_dir / "qr-tab.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(qr_part),
        })
        compose_side_by_side(todo_part, qr_part, out_dir / "guide-08-todo-qr.png", target_width=1280)
        record("guide-08-todo-qr.png", cap("待办与二维码面板（待办分类与逾期标记 + 二维码卡片列表）", "Todos & QR codes panel (categories and due badges + scannable QR cards)"))

        # ------------------------------------------------------------------
        # 12. guide-01-setup.png (real SettingsPanelView: general + permissions side-by-side, wide enough so nothing truncates)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "settings",
            "screen": "retina",
            "section": "general",
            "width": 780,
            "height": 540,
        })
        wait_ui(0.7)
        set_gen_part = tmp_dir / "settings-general.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(set_gen_part),
        })
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "settings",
            "screen": "retina",
            "section": "permissions",
            "width": 780,
            "height": 540,
        })
        wait_ui(0.7)
        set_perm_part = tmp_dir / "settings-permissions.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(set_perm_part),
        })
        compose_side_by_side(set_gen_part, set_perm_part, out_dir / "guide-01-setup.png", target_width=1280)
        record("guide-01-setup.png", cap("设置 › 通用与权限（辅助功能与屏幕录制已授权）", "Settings › General & Permissions (Accessibility and Screen Recording granted)"))

        # ------------------------------------------------------------------
        # 13. guide-03-quick-actions.png (real SettingsPanelView: shortcuts)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        show_bg("light")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "settings",
            "screen": "retina",
            "section": "shortcuts",
            "width": 840,
            "height": 640,
        })
        wait_ui(0.7)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": canvas_rect,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-03-quick-actions.png"),
        })
        record("guide-03-quick-actions.png", cap("设置 › 快捷键与快速操作规则列表", "Settings › Shortcuts and Quick Action rules"))

        # ------------------------------------------------------------------
        # 14. guide-10-storage.png (real SettingsPanelView: history & storage)
        # ------------------------------------------------------------------
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "settings",
            "screen": "retina",
            "section": "history",
            "width": 840,
            "height": 640,
        })
        wait_ui(0.7)
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": True,
            "cropRect": canvas_rect,
            "outputWidth": 1280,
            "out": str(out_dir / "guide-10-storage.png"),
        })
        record("guide-10-storage.png", cap("设置 › 历史与存储上限及清空历史（保护收藏夹）", "Settings › History & Storage limits and history cleanup (preserving favorites)"))

        # ------------------------------------------------------------------
        # 15. guide-10-themes.png (real SettingsPanelView glass + real dark dropdown side-by-side)
        # ------------------------------------------------------------------
        reset_scene(theme="glass", style="cards", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "settings.patch", {"glassOpacity": 0.45})
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "settings",
            "screen": "retina",
            "section": "appearance",
            "width": 780,
            "height": 540,
        })
        wait_ui(0.7)
        theme_part = tmp_dir / "settings-themes.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(theme_part),
        })
        reset_scene(theme="ink", style="cursor", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "dropdown",
            "screen": "retina",
            "autoHide": False,
            "tab": "favorites",
            "x": rx + 420,
            "y": ry + 560,
        })
        wait_ui(0.7)
        dark_drop_part = tmp_dir / "dropdown-dark.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(dark_drop_part),
        })
        compose_side_by_side(theme_part, dark_drop_part, out_dir / "guide-10-themes.png", target_width=1280)
        record("guide-10-themes.png", cap("主题选择（流光玻璃不透明度滑块）与暗夜墨色面板效果", "Appearance themes (Liquid Glass translucency slider) and dark Ink panel"))

        # ------------------------------------------------------------------
        # 16. app-preview-4-toolkit.png (1280x800: clean non-overlapping Collage + Todo pair!)
        # ------------------------------------------------------------------
        reset_scene(theme="paper", style="cards", placement="bottom")
        run_cli(cli_bin, data_dir, "backdrop.hide")
        run_cli(cli_bin, data_dir, "panel.show", {
            "panel": "collage",
            "screen": "retina",
            "width": 1040,
            "height": 680,
            "aspect": "1x1",
            "template": "1x1-grid-2x2",
            "autoFill": True,
        })
        wait_ui(0.9)
        collage_part = tmp_dir / "collage-single.png"
        run_cli(cli_bin, data_dir, "capture.self", {
            "screen": "retina",
            "includeBackdrop": False,
            "out": str(collage_part),
        })
        compose_side_by_side(collage_part, todo_part, out_dir / "app-preview-4-toolkit.png", target_width=1280, target_height=800)
        record("app-preview-4-toolkit.png", cap("新版拼图工作台与待办二维码面板", "Collage studio and Todos / QR codes panel"))

        # Write manifest.json
        manifest = {
            "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "engine": "SCScreenshotManager-L2-RealWindows",
            "language": args.lang,
            "totalCount": len(manifest_entries),
            "screenshots": manifest_entries,
        }
        (out_dir / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"All {len(manifest_entries)} real screenshots written to {out_dir}", flush=True)
        return 0
    finally:
        try:
            run_cli(cli_bin, data_dir, "app.quit")
            time.sleep(0.5)
        except Exception:
            pass
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
