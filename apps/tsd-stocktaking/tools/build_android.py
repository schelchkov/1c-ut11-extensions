#!/usr/bin/env python3
"""Build with an installed toolchain or the repository's ignored portable tools."""
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import sys

PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--tools-dir", type=Path)
parser.add_argument("tasks", nargs="*", default=[":core:coreTest", ":app:assembleDebug", ":app:lintDebug"])
args = parser.parse_args()
tools = args.tools_dir
if tools is None:
    tools = next((p / "local/android-tools" for p in PROJECT.parents if (p / "local/android-tools/gradle-8.9").is_dir()), None)
env = os.environ.copy()
if tools:
    tools = tools.resolve()
    jdk = next(tools.glob("jdk-*/Contents/Home"), None)
    if jdk is None:
        sys.exit("В каталоге переносимых инструментов не найден JDK 17.")
    env["JAVA_HOME"] = str(jdk)
    env["ANDROID_HOME"] = str(tools / "sdk")
    env["ANDROID_USER_HOME"] = str(tools / "android-user")
    env["GRADLE_USER_HOME"] = str(tools / "gradle-cache")
    env["PATH"] = str(jdk / "bin") + os.pathsep + env.get("PATH", "")
    gradle = str(tools / "gradle-8.9/bin/gradle")
else:
    gradle = str(PROJECT / "gradlew") if (PROJECT / "gradlew").is_file() else shutil.which("gradle")
    if not gradle:
        sys.exit("Нужны JDK 17, Android SDK 35 и Gradle 8.9. См. README приложения.")
tasks = args.tasks or [":core:coreTest", ":app:assembleDebug", ":app:lintDebug"]
sys.exit(subprocess.call([gradle, "--no-daemon", "--console=plain", *tasks], cwd=PROJECT, env=env))
