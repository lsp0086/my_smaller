#!/usr/bin/env python3
"""从 desktop_icon_kit 的 master PNG 补齐 Android/iOS 启动图标。

desktop_icon_kit 只覆盖 macOS / Windows / Linux；本脚本用同一张 1024 master
（assets/icon/app_icon.png）生成移动两端，保证五端图标一致：

- Android: mipmap-mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi 的 ic_launcher.png
- iOS:     按 ios/.../AppIcon.appiconset/Contents.json 的文件名与像素尺寸生成

iOS 图标不允许包含 alpha 通道，因此先经 JPEG(q100) 往返得到纯 RGB 母版
（源 SVG 满幅不透明，无任何透明像素，视觉无损）。仅依赖 python3 标准库 +
系统 sips，可在项目根重复运行。
"""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MASTER = ROOT / "assets" / "icon" / "app_icon.png"
IOS_SET = ROOT / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
IOS_CONTENTS = IOS_SET / "Contents.json"
ANDROID_RES = ROOT / "android" / "app" / "src" / "main" / "res"

# Flutter 默认 mipmap 密度 -> 启动图标边长(px)。
ANDROID_DENSITIES = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}


def run(cmd: list[str]) -> None:
    # sips 的常规输出丢弃；stderr 继承，失败时能看到原因。
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)


def make_rgb_master() -> Path:
    """RGBA PNG -> JPEG(q100，无 alpha) -> 纯 RGB PNG。"""
    tmp = Path(tempfile.mkdtemp(prefix="msz_ios_"))
    jpg = tmp / "master.jpg"
    rgb = tmp / "master_rgb.png"
    run([
        "sips", "-s", "format", "jpeg", "-s", "formatOptions", "100",
        str(MASTER), "--out", str(jpg),
    ])
    run(["sips", "-s", "format", "png", str(jpg), "--out", str(rgb)])
    return rgb


def sips_resize(src: Path, px: int, out: Path) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    # -z <pixelsH> <pixelsW>；启动图标均为正方形。
    run(["sips", "-z", str(px), str(px), str(src), "--out", str(out)])


def gen_ios(rgb_master: Path) -> int:
    data = json.loads(IOS_CONTENTS.read_text(encoding="utf-8"))
    count = 0
    for img in data["images"]:
        filename = img.get("filename")
        if not filename:
            continue  # 未分配文件名的槽位跳过（当前模板全部已分配）。
        logical = float(img["size"].split("x")[0])
        scale = int(img["scale"].rstrip("x"))
        px = round(logical * scale)  # 83.5x83.5@2x -> 167
        sips_resize(rgb_master, px, IOS_SET / filename)
        count += 1
    return count


def gen_android(rgb_master: Path) -> int:
    count = 0
    for density, px in ANDROID_DENSITIES.items():
        out = ANDROID_RES / f"mipmap-{density}" / "ic_launcher.png"
        sips_resize(rgb_master, px, out)
        count += 1
    return count


def main() -> int:
    if not MASTER.exists():
        print(
            f"✗ 找不到 master 图标: {MASTER}\n"
            "  请先运行 desktop_icon_kit 的 gen_icons 生成桌面图标与 master PNG。",
            file=sys.stderr,
        )
        return 1
    if not IOS_CONTENTS.exists():
        print(f"✗ 找不到 iOS Contents.json: {IOS_CONTENTS}", file=sys.stderr)
        return 1

    rgb_master = make_rgb_master()
    ios_n = gen_ios(rgb_master)
    and_n = gen_android(rgb_master)
    print(f"✓ iOS 生成 {ios_n} 个 AppIcon 文件（无 alpha）-> {IOS_SET}")
    print(f"✓ Android 生成 {and_n} 个 mipmap/ic_launcher.png -> {ANDROID_RES}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
