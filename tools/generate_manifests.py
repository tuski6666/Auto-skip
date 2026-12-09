#!/usr/bin/env python3
"""
generate_manifests.py - Generate AltSource JSON (altsource.json) and plugin checksum
manifest (plugins.json) from built AutoSkip artifacts.

Strict compliance:
- altsource.json hosts ONLY our own first-party AutoSkipSample.ipa (never third-party apps).
- plugins.json states clearly that dylib/deb plugins must be manually imported via
  LiveContainer Tweaks (never claims silent dylib auto-updates via AltSource).
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
from pathlib import Path
from typing import Any, Dict, Optional, Tuple


def sha256_and_size(path: Optional[Path]) -> Tuple[str, int]:
    if path is None or not path.is_file():
        return ("", 0)
    h = hashlib.sha256()
    size = 0
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
            size += len(chunk)
    return (h.hexdigest(), size)


def build_altsource(
    *,
    ipa_url: str,
    icon_url: str,
    ipa_sha256: str,
    ipa_size: int,
    sample_version: str,
    sample_build: str,
    now_iso: str,
) -> Dict[str, Any]:
    localized_desc = (
        "AutoSkipMVP 自研自有版权极简测试样例（纯 Objective-C + UIKit，零第三方依赖）。"
        "启动展示 5 秒模拟开屏广告（含右上角标准 UIButton「跳过 5」倒计时与底部「重新触发开屏」），"
        "用于在 LiveContainer 中 10 分钟快速验证 AutoSkipMVP.dylib 是否生效并隔离环境故障与目标 App 故障。"
    )
    ver_desc = "包含 5 秒模拟开屏倒计时、测试通过主页与重新触发开屏按钮；arm64 / iOS 15.0+。"
    version_entry: Dict[str, Any] = {
        "version": sample_version,
        "buildVersion": sample_build,
        "date": now_iso,
        "localizedDescription": ver_desc,
        "downloadURL": ipa_url,
        "size": ipa_size,
        "minOSVersion": "15.0",
    }
    if ipa_sha256:
        version_entry["sha256"] = ipa_sha256

    app_entry: Dict[str, Any] = {
        "name": "AutoSkip 测试样例",
        "bundleIdentifier": "com.tuski6666.autoskipsample",
        "developerName": "tuski6666",
        "subtitle": "5 秒模拟开屏 · 10 分钟验证 AutoSkipMVP 注入",
        "localizedDescription": localized_desc,
        "iconURL": icon_url,
        "tintColor": "#2563EB",
        "category": "utilities",
        "version": sample_version,
        "versionDate": now_iso,
        "versionDescription": ver_desc,
        "downloadURL": ipa_url,
        "size": ipa_size,
        "minOSVersion": "15.0",
        "permissions": [],
        "versions": [version_entry],
    }
    if ipa_sha256:
        app_entry["sha256"] = ipa_sha256

    return {
        "name": "AutoSkipMVP Official Sample Source",
        "subtitle": "自有版权极简测试样例源（不含任何第三方 App）",
        "description": "仅托管 AutoSkipMVP 自研开源测试样例 AutoSkipSample.ipa，供 LiveContainer / SideStore / AltStore 快速导入验证环境。",
        "iconURL": icon_url,
        "website": "https://github.com/tuski6666/Auto-skip",
        "tintColor": "#2563EB",
        "apps": [app_entry],
        "news": [],
    }


def build_plugins_manifest(
    *,
    plugin_version: str,
    release_base_url: str,
    dylib_info: Tuple[str, int],
    deb_info: Tuple[str, int],
    fix_siri_info: Tuple[str, int],
    now_iso: str,
) -> Dict[str, Any]:
    base = release_base_url.rstrip("/")
    return {
        "schemaVersion": 1,
        "project": "AutoSkipMVP",
        "repository": "https://github.com/tuski6666/Auto-skip",
        "version": plugin_version,
        "updatedAt": now_iso,
        "distributionPolicy": "manual-tweak-import",
        "notice": (
            "本清单仅用于版本与 SHA-256 完整性校验。"
            "AutoSkipMVP.dylib / AutoSkipMVP.deb / FixSiriCrash.dylib 仍通过 LiveContainer 原生 Tweaks 管理页手动导入或替换"
            "（或由 TrollFools / Feather / Esign 导入），不会也不支持通过 AltSource 静默自动更新 dylib。"
        ),
        "plugins": [
            {
                "id": "com.tuski6666.autoskipmvp.dylib",
                "name": "AutoSkipMVP.dylib",
                "version": plugin_version,
                "format": "dylib",
                "arch": "arm64",
                "minOSVersion": "15.0",
                "signed": False,
                "size": dylib_info[1],
                "sha256": dylib_info[0],
                "downloadURL": f"{base}/AutoSkipMVP.dylib",
                "compatibility": "主力推荐：LiveContainer Tweaks 目录（换一次全局生效）/ TrollFools / Sideloadly",
                "notes": "L2 商业开屏 SDK 静音 + L3 极速视图跳过 + 非阻塞灵动胶囊 + 脱敏 report.txt。",
            },
            {
                "id": "com.tuski6666.autoskipmvp",
                "name": "AutoSkipMVP.deb",
                "version": plugin_version,
                "format": "deb",
                "arch": "iphoneos-arm64",
                "minOSVersion": "15.0",
                "signed": False,
                "size": deb_info[1],
                "sha256": deb_info[0],
                "downloadURL": f"{base}/AutoSkipMVP.deb",
                "compatibility": "手机端签名工具：Feather / Esign 直接导入（内含 com.apple.UIKit Filter plist）",
                "notes": "标准 Substrate 包结构，打包自 AutoSkipMVP.dylib 与 AutoSkipMVP.plist。",
            },
            {
                "id": "com.tuski6666.fixsiricrash.dylib",
                "name": "FixSiriCrash.dylib",
                "version": plugin_version,
                "format": "dylib",
                "arch": "arm64",
                "minOSVersion": "15.0",
                "signed": False,
                "size": fix_siri_info[1],
                "sha256": fix_siri_info[0],
                "downloadURL": f"{base}/FixSiriCrash.dylib",
                "compatibility": "按需独立补丁：仅用于免费 Apple ID 侧载触发 INPreferences/Siri 权限闪退的宿主 App",
                "notes": "与 AutoSkipMVP.dylib 完全解耦，正常 App 无需启用。",
            },
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate AutoSkip altsource.json and plugins.json manifests.")
    parser.add_argument("--out-altsource", type=Path, required=True)
    parser.add_argument("--out-plugins", type=Path, required=True)
    parser.add_argument("--sample-ipa", type=Path, default=None)
    parser.add_argument("--dylib", type=Path, default=None)
    parser.add_argument("--deb", type=Path, default=None)
    parser.add_argument("--fix-siri", type=Path, default=None)
    parser.add_argument("--plugin-version", default="0.3.0")
    parser.add_argument("--sample-version", default="1.0.0")
    parser.add_argument("--sample-build", default="1")
    parser.add_argument(
        "--ipa-url",
        default="https://tuski6666.github.io/Auto-skip/sample/AutoSkipSample.ipa",
    )
    parser.add_argument(
        "--icon-url",
        default="https://tuski6666.github.io/Auto-skip/assets/app-icon.png",
    )
    parser.add_argument(
        "--release-base-url",
        default="https://tuski6666.github.io/Auto-skip/plugins",
    )
    parser.add_argument("--timestamp", default=None)
    args = parser.parse_args()

    now_iso = args.timestamp or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    ipa_info = sha256_and_size(args.sample_ipa)
    dylib_info = sha256_and_size(args.dylib)
    deb_info = sha256_and_size(args.deb)
    fix_siri_info = sha256_and_size(args.fix_siri)

    altsource = build_altsource(
        ipa_url=args.ipa_url,
        icon_url=args.icon_url,
        ipa_sha256=ipa_info[0],
        ipa_size=ipa_info[1],
        sample_version=args.sample_version,
        sample_build=args.sample_build,
        now_iso=now_iso,
    )
    plugins = build_plugins_manifest(
        plugin_version=args.plugin_version.lstrip("v"),
        release_base_url=args.release_base_url,
        dylib_info=dylib_info,
        deb_info=deb_info,
        fix_siri_info=fix_siri_info,
        now_iso=now_iso,
    )

    args.out_altsource.parent.mkdir(parents=True, exist_ok=True)
    args.out_plugins.parent.mkdir(parents=True, exist_ok=True)
    args.out_altsource.write_text(json.dumps(altsource, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    args.out_plugins.write_text(json.dumps(plugins, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
