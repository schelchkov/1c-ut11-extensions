#!/usr/bin/env python3
"""Package the already-built candidate and verify hashes after extracting its ZIP."""
import argparse
import hashlib
import json
import platform
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = re.search(r'let value = "([^"]+)"', (ROOT / "apps/product-content-helper/Sources/CardsCore/AppVersion.swift").read_text()).group(1)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    out = args.output.resolve()
    app = out / "Карточки 1С.app"
    archive_name = f"Карточки-1С-{VERSION}.zip"
    extension_source = ROOT / "src/product-cards-extension"
    metadata = ET.parse(extension_source / "designer/Configuration.xml")
    extension_version = metadata.findtext("./m:Configuration/m:Properties/m:Version",
                                         namespaces={"m": "http://v8.1c.ru/8.3/MDClasses"})
    if (out / "manifest.json").exists():
        existing = json.loads((out / "manifest.json").read_text())
        if existing["version"] != VERSION or existing.get("one_c", {}).get("source_version") != extension_version:
            raise RuntimeError("Use a separate output directory for a new app or extension version")
    status = subprocess.run(["git", "status", "--porcelain"], cwd=ROOT,
                            capture_output=True, text=True, check=True).stdout
    if status.strip():
        raise RuntimeError("Commit the candidate source before packaging")
    # Finder may decorate our generated bundle between building and packaging.
    # Keep quarantine/security attributes intact; remove only decorative metadata.
    for path in [app, *app.rglob("*")]:
        attributes = subprocess.run(["/usr/bin/xattr", str(path)], capture_output=True, text=True, check=True).stdout.splitlines()
        for attribute in ("com.apple.FinderInfo", "com.apple.ResourceFork"):
            if attribute in attributes:
                subprocess.run(["/usr/bin/xattr", "-d", attribute, str(path)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    checks = subprocess.run([str(ROOT / "apps/product-content-helper/.build/release/cards-checks")],
                            capture_output=True, text=True, check=True).stdout
    summary = re.search(r"Проверок: (\d+), ошибок: 0\.", checks)
    if not summary or int(summary.group(1)) == 0 or f"Версия: {VERSION}" not in checks:
        raise RuntimeError("Unexpected native checks result")
    commit = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT,
                            capture_output=True, text=True, check=True).stdout.strip()
    report_path = ROOT / f"docs/releases/product-cards-extension-{extension_version}-static.json"
    if not report_path.is_file():
        report_path = ROOT / f"docs/research/product-cards-extension-{extension_version}-static.json"
    static_report = json.loads(report_path.read_text(encoding="utf-8"))
    for name, expected in static_report["sha256"].items():
        if hashlib.sha256((extension_source / name).read_bytes().replace(b"\r\n", b"\n")).hexdigest() != expected:
            raise RuntimeError("Extension source changed after static checks: " + name)
    shutil.copyfile(report_path, out / "1c-static-checks.json")
    shutil.copytree(extension_source, out / "1c-extension", dirs_exist_ok=True)
    update_guide = f"docs/install/product-cards-extension-{extension_version}.md"
    shutil.copyfile(ROOT / update_guide, out / "Обновление 1С.md")
    (out / "1c-extension/README.md").write_text(
        f"# Расширение 1С\n\nИсходники кандидата КТ_КарточкиТоваров {extension_version}. "
        "Обновление и проверка — в ../Обновление 1С.md. Первый обмен — в ../Инструкция.md.\n",
        encoding="utf-8")
    for src, dst in [
        (f"docs/install/product-content-helper-{VERSION}.md", "Инструкция.md"),
        ("docs/extensions/product-content-helper.md", "Архитектура.md"),
        (f"docs/testing/product-content-helper-{VERSION}.md", "Проверки.md")
    ]:
        content = (ROOT / src).read_text(encoding="utf-8")
        content = content.replace(f"../install/product-content-helper-{VERSION}.md", "Инструкция.md")
        content = content.replace(f"../testing/product-content-helper-{VERSION}.md", "Проверки.md")
        (out / dst).write_text(content, encoding="utf-8")
    source = out / "source"
    ignore = shutil.ignore_patterns(".build", ".swiftpm", ".DS_Store", "__pycache__")
    for name in ["apps/product-content-helper", "src/product-content-exchange", "src/product-cards-extension"]:
        shutil.copytree(ROOT / name, source / name, dirs_exist_ok=True, ignore=ignore)
    for name in ["build_product_cards.py", "prepare_product_exchange.py", "audit_product_exchange.py",
                 "prepare_product_cards_extension.py", "audit_product_cards_extension.py", "package_product_cards.py"]:
        target = source / "tools" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / "tools" / name, target)
    for name in [f"docs/install/product-content-helper-{VERSION}.md", "docs/extensions/product-content-helper.md",
                 f"docs/testing/product-content-helper-{VERSION}.md", update_guide,
                 str(report_path.relative_to(ROOT))]:
        target = source / name; target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, target)
    (out / "native-checks.txt").write_text(checks, encoding="utf-8")
    manifest = {
        "name": "Карточки 1С",
        "version": VERSION,
        "status": "candidate",
        "source_commit": commit,
        "platform": "macOS Apple Silicon",
        "minimum_target_macos": "13.0",
        "tested_macos": platform.mac_ver()[0],
        "native_checks_passed": int(summary.group(1)),
        "one_c": {
            "component": "configuration_extension",
            "name": "КТ_КарточкиТоваров",
            "source_version": extension_version,
            "platform": "8.3.22.1750",
            "configuration": "УТ 11.5.12.64",
            "compatibility": "8.3.17",
            "cfe_built": False,
            "bsl_compiled": False,
            "applicability_checked": False,
            "static_checks_passed": static_report["checks_count"],
            "tested_in_infobase": False
        },
        "application_binary_sha256": sha(app / "Contents/MacOS/ProductCards"),
        "runtime_dependencies": [],
        "original_workbooks_included": False
    }
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    excluded = {archive_name, "SHA256SUMS", "ARCHIVE_SHA256SUMS"}
    files = sorted((p for p in out.rglob("*") if p.is_file() and p.name not in excluded), key=lambda p: p.relative_to(out).as_posix())
    if any(p.is_symlink() for p in files):
        raise RuntimeError("Unexpected symlink in package")
    (out / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.relative_to(out).as_posix()}\n" for p in files), encoding="utf-8")
    archive = out / archive_name
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as stream:
        for p in files + [out / "SHA256SUMS"]:
            stream.write(p, p.relative_to(out).as_posix())
    with zipfile.ZipFile(archive) as stream:
        info = stream.getinfo("Карточки 1С.app/Contents/MacOS/ProductCards")
        if not ((info.external_attr >> 16) & 0o111):
            raise RuntimeError("Application executable permission lost in ZIP")
    with tempfile.TemporaryDirectory(prefix="product-cards-package-") as folder:
        extracted = Path(folder)
        with zipfile.ZipFile(archive) as stream:
            if stream.testzip() is not None:
                raise RuntimeError("ZIP CRC failed")
            stream.extractall(extracted)
        for p in files:
            if sha(p) != sha(extracted / p.relative_to(out)):
                raise RuntimeError(f"Hash mismatch: {p.name}")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(extracted / app.name)], check=True)
    (out / "ARCHIVE_SHA256SUMS").write_text(f"{sha(archive)}  {archive.name}\n", encoding="utf-8")
    print(json.dumps({"archive": str(archive), "bytes": archive.stat().st_size,
                      "sha256": sha(archive), "files_verified": len(files),
                      "cfe_built": False}, ensure_ascii=False))

if __name__ == "__main__":
    main()
