#!/usr/bin/env python3
"""Build the native macOS candidate using Apple's tools; no runtime dependencies."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "apps/product-content-helper"
VERSION = re.search(r'let value = "([^"]+)"', (PACKAGE / "Sources/CardsCore/AppVersion.swift").read_text()).group(1)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--bundle-id", default="ru.local.product-cards")
    args = parser.parse_args()
    cache = PACKAGE / ".build/module-cache"
    cache.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(cache), SWIFTPM_MODULECACHE_OVERRIDE=str(cache))
    subprocess.run(["swift", "build", "--configuration", "release", "--disable-sandbox",
                    "--cache-path", ".build/cache", "--config-path", ".build/config",
                    "--security-path", ".build/security"], cwd=PACKAGE, env=env, check=True)
    args.output.mkdir(parents=True, exist_ok=True)
    app = args.output / "Карточки 1С.app"
    binary_dir = app / "Contents/MacOS"
    resources = app / "Contents/Resources"
    binary_dir.mkdir(parents=True, exist_ok=True)
    resources.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(PACKAGE / ".build/release/ProductCards", binary_dir / "ProductCards")
    (binary_dir / "ProductCards").chmod(0o755)
    info = {
        "CFBundleExecutable": "ProductCards",
        "CFBundleIdentifier": args.bundle_id,
        "CFBundleName": "Карточки 1С",
        "CFBundleDisplayName": "Карточки 1С",
        "CFBundleDevelopmentRegion": "ru",
        "CFBundleLocalizations": ["ru"],
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION.split("-")[0],
        "CFBundleVersion": "4",
        "LSMinimumSystemVersion": "13.0",
        "NSHighResolutionCapable": True,
        "NSHumanReadableCopyright": "Локальный помощник для УТ 11.5",
        "CFBundleDocumentTypes": [{
            "CFBundleTypeName": "Каталог карточек 1С",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": ["public.json", "org.openxmlformats.spreadsheetml.sheet"]
        }],
    }
    with (app / "Contents/Info.plist").open("wb") as stream:
        plistlib.dump(info, stream)
    # Finder can add decorative metadata while this local candidate is previewed.
    # Remove only these two attributes from our generated bundle before signing.
    # Quarantine and other security attributes are never changed.
    for path in [app, *app.rglob("*")]:
        attributes = subprocess.run(["/usr/bin/xattr", str(path)], capture_output=True, text=True, check=True).stdout.splitlines()
        for attribute in ("com.apple.FinderInfo", "com.apple.ResourceFork"):
            if attribute in attributes:
                subprocess.run(["/usr/bin/xattr", "-d", attribute, str(path)], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    print(app)

if __name__ == "__main__":
    main()
