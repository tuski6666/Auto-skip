#!/usr/bin/env python3
"""
scan_ipa_sdks.py - Batch IPA Commercial Ad SDK & Splash Class Scanner

Pure Python 3 standard library tool (Windows / macOS / Linux).
Streams `.ipa` archives (single file or directory) to inspect:
  1. Info.plist metadata (App Name, Bundle ID, Version, Main Executable)
  2. Embedded Frameworks/ & dylibs
  3. Supported AutoSkipMVP v0.3 L2 SDKs
  4. Uncovered commercial Ad SDKs (TopOn, Sigmob, AdMob, GroMore, Pangle Global, JD, etc.)
  5. Suspected *Splash* Objective-C / Swift class candidates

Usage:
  python3 tools/scan_ipa_sdks.py /path/to/app.ipa
  python3 tools/scan_ipa_sdks.py /path/to/ipa_dir --markdown report.md
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import os
import plistlib
import re
import sys
import zipfile
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple


# Supported L2 SDKs in AutoSkipMVP v0.3 (keep in sync with AutoSkipSDKBlocker.m)
SUPPORTED_L2_SDKS: Dict[str, Tuple[str, ...]] = {
    "CSJ / Pangle (穿山甲)": (
        "BUSplashAd",
        "CSJSplashAd",
        "BUSplashAdView",
        "BUAdSDK",
        "CSJAdSDK",
    ),
    "Baidu MobAd (百青藤)": (
        "BaiduMobAdSplash",
        "BaiduMobAdSDK",
    ),
    "Meishu (美数)": (
        "MSSplashAd",
        "MSSplashScreenView",
        "MSAdSDK",
    ),
    "GDT / Tencent (优量汇)": (
        "GDTSplashAd",
        "GDTSDKConfig",
    ),
    "Kuaishou (快手)": (
        "KSSplashAdView",
        "KSAdSplashManager",
        "KSAdSDK",
    ),
}

# Known commercial Ad SDKs not yet covered (or partially uncovered) by v0.3 L2
UNCOVERED_AD_SDKS: Dict[str, Tuple[str, ...]] = {
    "GroMore / CSJMediation": (
        "BUMSplashAd",
        "ABUAdSDK",
        "ABMSplashAd",
        "CSJMediation",
        "GMSplashAd",
    ),
    "Pangle Global (海外穿山甲)": (
        "PAGLAppOpenAd",
        "PAGAppOpenAd",
        "PAGSdk",
    ),
    "TopOn / AnyThink": (
        "ATAdManager",
        "ATSplash",
        "ATSplashManager",
        "AnyThinkSplash",
        "AnyThinkSDK",
    ),
    "Sigmob / Wind / WindMill": (
        "WindSplashAd",
        "WindMillSplashAd",
        "WindAds",
        "Sigmob",
    ),
    "Google AdMob / GAM": (
        "GADAppOpenAd",
        "GAMAppOpenAd",
        "GADMobileAds",
        "GoogleMobileAds",
    ),
    "Mintegral": (
        "MTGSplashAD",
        "MTGSDK",
        "MTGAdSDK",
    ),
    "JD Ad / JADYun (京东联盟)": (
        "JADSplash",
        "JADSplashView",
        "JADYunSDK",
        "JADAdSDK",
    ),
    "Alimama / Tanx (阿里妈妈)": (
        "TanxSplash",
        "TXAdSplash",
        "AlimamaAd",
        "TanxSDK",
    ),
    "BeiZi / AdScope (倍孜)": (
        "BeiZiSplash",
        "BeiZiSDK",
        "AdScopeSplash",
    ),
    "AppLovin MAX": (
        "MAAppOpenAd",
        "ALSdk",
        "AppLovinSDK",
    ),
    "QuMeng / Octopus (趣盟/章鱼)": (
        "QMSplashAd",
        "OctopusSplash",
        "OctopusAdSDK",
    ),
    "InMobi / Unity / IronSource": (
        "IMInterstitial",
        "InMobiSDK",
        "UnityAds",
        "IronSource",
        "LPMAppOpenAd",
    ),
}

KNOWN_L2_CLASS_SET: Set[str] = {
    "BUSplashAd",
    "CSJSplashAd",
    "BUSplashAdView",
    "BaiduMobAdSplash",
    "MSSplashAd",
    "MSSplashScreenView",
    "GDTSplashAd",
    "KSSplashAdView",
    "KSAdSplashManager",
}

# Build fast compiled byte regexes once at import time
_ALL_SDK_MARKERS: List[str] = sorted(
    {
        marker
        for group in (SUPPORTED_L2_SDKS, UNCOVERED_AD_SDKS)
        for markers in group.values()
        for marker in markers
    },
    key=len,
    reverse=True,
)
_MARKER_BYTES_RE = re.compile(
    b"(?<![A-Za-z0-9_])(" + b"|".join(re.escape(m.encode("ascii")) for m in _ALL_SDK_MARKERS) + b")(?![A-Za-z0-9_])"
)

# Match plausible ObjC / Swift class-like tokens containing Splash / AdSplash
_SPLASH_TOKEN_RE = re.compile(
    rb"(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]{2,78}(?:[Ss]plash|AdSplash)[A-Za-z0-9_]{0,40})(?![A-Za-z0-9_])"
)
_OBJC_CLASS_PREFIX_RE = re.compile(r"^(?:[A-Z]{2,}[A-Za-z0-9_]*|_TtC\d+)")

# Skip obviously noisy non-class identifiers
_NOISE_SUBSTRINGS = (
    "splash_screen",
    "splashview_bg",
    "splash_image",
    "splash_logo",
    "splash_icon",
    "UIApplication",
    "UILaunch",
)

STREAM_CHUNK_SIZE = 4 * 1024 * 1024  # 4 MB
STREAM_OVERLAP = 256


@dataclasses.dataclass
class IPAScanResult:
    file_path: str
    file_name: str
    app_name: str
    bundle_id: str
    version: str
    executable_name: str
    frameworks: List[str]
    supported_sdks: List[str]
    uncovered_sdks: List[str]
    splash_candidates: List[str]
    matched_markers: List[str]
    warnings: List[str]


def _decode_ascii_safe(raw: bytes) -> str:
    return raw.decode("ascii", errors="ignore")


def _is_plausible_splash_class(token: str) -> bool:
    if token in KNOWN_L2_CLASS_SET:
        return False
    if len(token) < 6 or len(token) > 96:
        return False
    lower = token.lower()
    if any(noise in lower for noise in _NOISE_SUBSTRINGS):
        return False
    # Prefer ObjC PascalCase prefixed classes (e.g. XYZSplashAd, ABMSplash) or Swift mangled classes
    if _OBJC_CLASS_PREFIX_RE.match(token):
        return True
    # Also allow MixedCase ending in Ad / View / Manager / Controller / SDK
    if re.search(r"(?:Ad|View|Manager|Controller|Loader|Provider|Handler|SDK)$", token):
        return True
    return False


def _scan_zip_member_streaming(
    zf: zipfile.ZipFile,
    member_name: str,
    found_markers: Set[str],
    splash_counts: Dict[str, int],
) -> None:
    """Stream a binary entry in 4 MB chunks with 256 B overlap to minimize memory usage."""
    with zf.open(member_name, "r") as stream:
        tail = b""
        while True:
            chunk = stream.read(STREAM_CHUNK_SIZE)
            if not chunk:
                break
            buf = tail + chunk

            for match in _MARKER_BYTES_RE.finditer(buf):
                found_markers.add(_decode_ascii_safe(match.group(1)))

            for match in _SPLASH_TOKEN_RE.finditer(buf):
                token = _decode_ascii_safe(match.group(1))
                if _is_plausible_splash_class(token):
                    splash_counts[token] = splash_counts.get(token, 0) + 1

            tail = buf[-STREAM_OVERLAP:] if len(buf) > STREAM_OVERLAP else buf


def _find_app_root_and_plist(zf: zipfile.ZipFile) -> Tuple[Optional[str], Optional[str]]:
    """Locate Payload/<App>.app/ and its Info.plist entry."""
    plist_candidates = [
        name
        for name in zf.namelist()
        if re.match(r"^Payload/[^/]+\.app/Info\.plist$", name)
    ]
    if not plist_candidates:
        return None, None
    plist_path = sorted(plist_candidates, key=len)[0]
    app_root = plist_path[: -len("Info.plist")]
    return app_root, plist_path


def _extract_frameworks(names: Sequence[str], app_root: str) -> Tuple[List[str], List[str]]:
    """Return (framework_display_names, embedded_binary_zip_paths)."""
    fw_prefix = f"{app_root}Frameworks/"
    framework_names: Set[str] = set()
    binary_paths: List[str] = []

    for name in names:
        if not name.startswith(fw_prefix):
            continue
        rel = name[len(fw_prefix) :]
        if not rel or rel.endswith("/"):
            continue
        parts = rel.split("/")
        top = parts[0]
        if top.endswith(".framework"):
            fw_base = top[: -len(".framework")]
            framework_names.add(fw_base)
            # Match main Mach-O inside Foo.framework/Foo
            if len(parts) == 2 and parts[1] == fw_base:
                binary_paths.append(name)
        elif top.endswith(".dylib") and len(parts) == 1:
            framework_names.add(top)
            binary_paths.append(name)

    return sorted(framework_names, key=str.lower), binary_paths


def _match_sdk_groups(
    found_markers: Set[str],
    framework_names: Sequence[str],
    group_map: Dict[str, Tuple[str, ...]],
) -> List[str]:
    fw_lower = {fw.lower() for fw in framework_names}
    matched: List[str] = []
    for sdk_label, markers in group_map.items():
        hit = False
        for marker in markers:
            if marker in found_markers or marker.lower() in fw_lower:
                hit = True
                break
        if hit:
            matched.append(sdk_label)
    return matched


def scan_single_ipa(ipa_path: Path, max_candidates: int = 15, scan_frameworks: bool = True) -> IPAScanResult:
    warnings: List[str] = []
    app_name = "-"
    bundle_id = "-"
    version = "-"
    executable_name = "-"
    frameworks: List[str] = []
    found_markers: Set[str] = set()
    splash_counts: Dict[str, int] = {}

    try:
        with zipfile.ZipFile(ipa_path, "r") as zf:
            all_names = zf.namelist()
            app_root, plist_entry = _find_app_root_and_plist(zf)
            if not app_root or not plist_entry:
                warnings.append("Missing Payload/*.app/Info.plist")
                return IPAScanResult(
                    file_path=str(ipa_path),
                    file_name=ipa_path.name,
                    app_name=app_name,
                    bundle_id=bundle_id,
                    version=version,
                    executable_name=executable_name,
                    frameworks=[],
                    supported_sdks=[],
                    uncovered_sdks=[],
                    splash_candidates=[],
                    matched_markers=[],
                    warnings=warnings,
                )

            try:
                plist_data = plistlib.loads(zf.read(plist_entry))
                app_name = str(
                    plist_data.get("CFBundleDisplayName")
                    or plist_data.get("CFBundleName")
                    or "-"
                )
                bundle_id = str(plist_data.get("CFBundleIdentifier") or "-")
                short_ver = str(plist_data.get("CFBundleShortVersionString") or "?")
                build_ver = str(plist_data.get("CFBundleVersion") or "")
                version = f"{short_ver} ({build_ver})" if build_ver and build_ver != short_ver else short_ver
                executable_name = str(plist_data.get("CFBundleExecutable") or "")
            except Exception as exc:
                warnings.append(f"Info.plist parse error: {exc}")

            frameworks, fw_binaries = _extract_frameworks(all_names, app_root)

            targets_to_scan: List[str] = []
            if executable_name:
                main_bin_entry = f"{app_root}{executable_name}"
                if main_bin_entry in all_names:
                    targets_to_scan.append(main_bin_entry)
                else:
                    warnings.append(f"Main binary not found: {main_bin_entry}")

            if scan_frameworks:
                targets_to_scan.extend(fw_binaries)

            for member in targets_to_scan:
                try:
                    info = zf.getinfo(member)
                    if info.file_size == 0:
                        continue
                    _scan_zip_member_streaming(zf, member, found_markers, splash_counts)
                except Exception as exc:
                    warnings.append(f"Scan error ({member}): {exc}")

    except zipfile.BadZipFile:
        warnings.append("Invalid or corrupted IPA/ZIP file")
    except OSError as exc:
        warnings.append(f"I/O error: {exc}")

    supported_sdks = _match_sdk_groups(found_markers, frameworks, SUPPORTED_L2_SDKS)
    uncovered_sdks = _match_sdk_groups(found_markers, frameworks, UNCOVERED_AD_SDKS)

    # Sort splash candidates by hit frequency descending, then alphabetically
    sorted_splash = sorted(
        splash_counts.items(),
        key=lambda kv: (-kv[1], kv[0]),
    )
    splash_candidates = [name for name, _ in sorted_splash[:max_candidates]]

    return IPAScanResult(
        file_path=str(ipa_path),
        file_name=ipa_path.name,
        app_name=app_name,
        bundle_id=bundle_id,
        version=version,
        executable_name=executable_name or "-",
        frameworks=frameworks,
        supported_sdks=supported_sdks,
        uncovered_sdks=uncovered_sdks,
        splash_candidates=splash_candidates,
        matched_markers=sorted(found_markers),
        warnings=warnings,
    )


def collect_ipa_files(inputs: Sequence[str], recursive: bool = False) -> List[Path]:
    collected: List[Path] = []
    seen: Set[Path] = set()
    for raw in inputs:
        p = Path(raw).expanduser()
        if not p.exists():
            print(f"[WARN] Path does not exist: {p}", file=sys.stderr)
            continue
        if p.is_file():
            if p.suffix.lower() == ".ipa":
                rp = p.resolve()
                if rp not in seen:
                    seen.add(rp)
                    collected.append(rp)
            else:
                print(f"[WARN] Skipping non-.ipa file: {p}", file=sys.stderr)
        elif p.is_dir():
            iterator: Iterable[Path] = p.rglob("*.ipa") if recursive else p.glob("*.ipa")
            for item in sorted(iterator):
                if item.is_file():
                    rp = item.resolve()
                    if rp not in seen:
                        seen.add(rp)
                        collected.append(rp)
    return collected


def _truncate(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    return text[: max(1, limit - 3)] + "..."


def format_terminal_table(results: Sequence[IPAScanResult], verbose: bool = False) -> str:
    headers = [
        "App (Version)",
        "Bundle ID",
        "Supported L2",
        "Uncovered Ad SDKs",
        "Suspected *Splash* Classes",
    ]
    rows: List[List[str]] = []
    for r in results:
        app_col = _truncate(f"{r.app_name} [{r.version}]", 26)
        bundle_col = _truncate(r.bundle_id, 28)
        sup_col = _truncate(", ".join(r.supported_sdks) if r.supported_sdks else "None", 28)
        unc_col = _truncate(", ".join(r.uncovered_sdks) if r.uncovered_sdks else "None", 32)
        cand_col = _truncate(
            ", ".join(r.splash_candidates[:5]) if r.splash_candidates else "None",
            44,
        )
        rows.append([app_col, bundle_col, sup_col, unc_col, cand_col])

    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], len(cell))

    def render_row(cols: Sequence[str]) -> str:
        return " | ".join(col.ljust(widths[i]) for i, col in enumerate(cols))

    sep = "-+-".join("-" * w for w in widths)
    lines = [render_row(headers), sep]
    for row in rows:
        lines.append(render_row(row))

    # Summary of uncovered SDKs across batch
    uncovered_freq: Dict[str, int] = {}
    for r in results:
        for sdk in r.uncovered_sdks:
            uncovered_freq[sdk] = uncovered_freq.get(sdk, 0) + 1

    lines.append("")
    lines.append(f"Scanned IPAs: {len(results)}")
    if uncovered_freq:
        ranked = sorted(uncovered_freq.items(), key=lambda kv: (-kv[1], kv[0]))
        summary_str = ", ".join(f"{name} ({cnt})" for name, cnt in ranked)
        lines.append(f"Uncovered SDK Priority Ranking: {summary_str}")
    else:
        lines.append("Uncovered SDK Priority Ranking: None detected")

    if verbose:
        lines.append("")
        lines.append("--- Detailed Per-IPA Findings ---")
        for r in results:
            lines.append(f"* {r.file_name} | {r.app_name} ({r.bundle_id}) v{r.version}")
            lines.append(f"  Frameworks ({len(r.frameworks)}): {', '.join(r.frameworks[:20]) or 'None'}")
            lines.append(f"  Matched Markers: {', '.join(r.matched_markers) or 'None'}")
            lines.append(f"  Splash Candidates ({len(r.splash_candidates)}): {', '.join(r.splash_candidates) or 'None'}")
            if r.warnings:
                lines.append(f"  Warnings: {'; '.join(r.warnings)}")

    return "\n".join(lines)


def format_markdown_report(results: Sequence[IPAScanResult]) -> str:
    lines: List[str] = [
        "# IPA Ad SDK & Splash Class Survey Report",
        "",
        f"Total scanned IPAs: **{len(results)}**",
        "",
        "| IPA | App | Bundle ID | Version | Supported L2 SDKs | Uncovered Ad SDKs | Top *Splash* Candidates |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for r in results:
        sup = ", ".join(r.supported_sdks) or "-"
        unc = ", ".join(r.uncovered_sdks) or "-"
        cands = ", ".join(f"`{c}`" for c in r.splash_candidates[:6]) or "-"
        lines.append(
            f"| `{r.file_name}` | {r.app_name} | `{r.bundle_id}` | {r.version} | {sup} | {unc} | {cands} |"
        )

    uncovered_freq: Dict[str, int] = {}
    for r in results:
        for sdk in r.uncovered_sdks:
            uncovered_freq[sdk] = uncovered_freq.get(sdk, 0) + 1

    lines.extend(["", "## Uncovered Ad SDK Priority Summary", ""])
    if uncovered_freq:
        for name, cnt in sorted(uncovered_freq.items(), key=lambda kv: (-kv[1], kv[0])):
            lines.append(f"- **{name}**: detected in {cnt} IPA(s)")
    else:
        lines.append("- None detected across scanned IPAs.")

    lines.extend(["", "## Per-App Details", ""])
    for r in results:
        lines.append(f"### {r.app_name} (`{r.bundle_id}`)")
        lines.append(f"- File: `{r.file_name}` | Version: `{r.version}` | Executable: `{r.executable_name}`")
        lines.append(f"- Supported L2 SDKs: {', '.join(r.supported_sdks) or 'None'}")
        lines.append(f"- Uncovered Ad SDKs: {', '.join(r.uncovered_sdks) or 'None'}")
        lines.append(f"- Matched Markers: {', '.join(f'`{m}`' for m in r.matched_markers) or 'None'}")
        lines.append(f"- *Splash* Candidates: {', '.join(f'`{c}`' for c in r.splash_candidates) or 'None'}")
        if r.frameworks:
            lines.append(f"- Embedded Frameworks ({len(r.frameworks)}): {', '.join(f'`{fw}`' for fw in r.frameworks[:30])}")
        if r.warnings:
            lines.append(f"- Warnings: {'; '.join(r.warnings)}")
        lines.append("")

    return "\n".join(lines)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Batch-scan iOS .ipa archives for supported L2 Ad SDKs, uncovered commercial Ad SDKs, and *Splash* class candidates."
    )
    parser.add_argument(
        "paths",
        nargs="+",
        help="One or more .ipa files or directories containing .ipa files.",
    )
    parser.add_argument(
        "-r",
        "--recursive",
        action="store_true",
        help="Recursively search directories for .ipa files.",
    )
    parser.add_argument(
        "--no-frameworks",
        action="store_true",
        help="Only scan the main app executable (skip scanning embedded Frameworks/* binaries).",
    )
    parser.add_argument(
        "--max-candidates",
        type=int,
        default=15,
        help="Maximum number of *Splash* candidate classes to record per IPA (default: 15).",
    )
    parser.add_argument(
        "-m",
        "--markdown",
        metavar="FILE",
        help="Write a detailed Markdown survey report to FILE.",
    )
    parser.add_argument(
        "--json",
        metavar="FILE",
        help="Write machine-readable JSON results to FILE.",
    )
    parser.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Print detailed per-IPA markers, frameworks, and candidates in terminal output.",
    )
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    ipa_files = collect_ipa_files(args.paths, recursive=args.recursive)
    if not ipa_files:
        print("No .ipa files found.", file=sys.stderr)
        return 1

    results: List[IPAScanResult] = []
    for ipa in ipa_files:
        results.append(
            scan_single_ipa(
                ipa,
                max_candidates=max(1, args.max_candidates),
                scan_frameworks=not args.no_frameworks,
            )
        )

    print(format_terminal_table(results, verbose=args.verbose))

    if args.markdown:
        md_path = Path(args.markdown)
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(format_markdown_report(results), encoding="utf-8")
        print(f"\nSaved Markdown report: {md_path}")

    if args.json:
        json_path = Path(args.json)
        json_path.parent.mkdir(parents=True, exist_ok=True)
        payload = [dataclasses.asdict(r) for r in results]
        json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"Saved JSON report: {json_path}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
