#!/usr/bin/env python3
"""Verify an uncertain HTTP write survives an app restart, on an emulator only."""
import argparse
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import time
import xml.etree.ElementTree as ET

PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--serial", default="emulator-5560")
parser.add_argument("--url", default="http://10.0.2.2:8766")
parser.add_argument("--server-database", required=True, type=Path)
parser.add_argument("--output", type=Path, default=PROJECT / "local/http-recovery")
args = parser.parse_args()
if not args.serial.startswith("emulator-"):
    parser.error("Проверка разрешена только в эмуляторе.")
tools = next((p / "local/android-tools" for p in PROJECT.parents if (p / "local/android-tools/sdk/platform-tools/adb").is_file()), None)
if tools is None:
    parser.error("Не найдены переносимые инструменты adb.")
env = os.environ.copy(); env["ANDROID_USER_HOME"] = str(tools / "android-user")
adb = [str(tools / "sdk/platform-tools/adb"), "-s", args.serial]
output = args.output.resolve(); output.mkdir(parents=True, exist_ok=True)
PACKAGE = "ru.schelchkov.stocktaking.debug"


def run(*command, binary=False):
    result = subprocess.run(adb + list(command), env=env, capture_output=True, timeout=30, check=True)
    return result.stdout if binary else result.stdout.decode("utf-8", errors="replace")


def dump():
    run("shell", "uiautomator", "dump", "/sdcard/tsd-http-recovery.xml")
    return ET.fromstring(run("shell", "cat", "/sdcard/tsd-http-recovery.xml"))


def texts(root):
    return "\n".join(n.get("text", "") for n in root.iter("node"))


def wait_for(expected):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        root = dump()
        if expected in texts(root):
            return root
        time.sleep(.2)
    (output / "failure.xml").write_bytes(ET.tostring(root))
    (output / "failure.png").write_bytes(run("exec-out", "screencap", "-p", binary=True))
    raise AssertionError("Не появился текст: " + expected + "\n" + texts(root))


def tap(item):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", item.attrib["bounds"]))
    run("shell", "input", "tap", str((x1+x2)//2), str((y1+y2)//2))


def click(root, text):
    tap(next(n for n in root.iter("node") if n.get("text", "").casefold() == text.casefold()))


def connect():
    click(wait_for("Проверено"), "Меню")
    click(wait_for("Подключение к компьютеру"), "Подключение к компьютеру")
    root = wait_for("Тестовый сервис")
    fields = [n for n in root.iter("node") if n.get("class") == "android.widget.EditText"]
    value = fields[0].get("text", "")
    if value != args.url:
        if value not in ("", "https://server/stocktaking"):
            raise AssertionError("Для этого сценария заранее задайте адрес " + args.url)
        tap(fields[0]); run("shell", "input", "text", args.url); root = dump()
    click(root, "Подключить")
    return wait_for("Антифриз тестовый")


def count_saved():
    path = args.server_database.resolve()
    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
        return db.execute("SELECT COUNT(*) FROM counts").fetchone()[0]


if count_saved() != 0:
    parser.error("Нужен свежий учебный сервер с пустым журналом и --drop-first-save-response.")
run("shell", "am", "start", "-W", "-n", PACKAGE + "/ru.schelchkov.stocktaking.MainActivity")
connect()
run("shell", "am", "broadcast", "-a", "android.intent.ACTION_DECODE_DATA", "--es", "barcode_string", "4600000000015")
wait_for("✓ 4600000000015"); run("shell", "input", "text", "1.25")
run("shell", "input", "keyevent", "66")
wait_for("Повторить отправку")
if count_saved() != 1:
    raise AssertionError("Сервер должен уже сохранить одну запись до потери ответа")
(output / "screen-unconfirmed.png").write_bytes(run("exec-out", "screencap", "-p", binary=True))
run("shell", "am", "force-stop", PACKAGE)
run("shell", "am", "start", "-W", "-n", PACKAGE + "/ru.schelchkov.stocktaking.MainActivity")
connect(); screen = wait_for("Проверено 1 / 10000")
if "Позиция 2" not in texts(screen) or count_saved() != 1:
    raise AssertionError("После перезапуска ожидались одна запись и следующая позиция")
(output / "screen-recovered.png").write_bytes(run("exec-out", "screencap", "-p", binary=True))
result = {"status": "passed", "serverRecords": 1, "uncertainWriteVisible": True,
          "appForceStopped": True, "reconnectedSameProfile": True, "duplicates": 0}
(output / "recovery-results.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
print("HTTP recovery passed: сохранение пережило потерю ответа и перезапуск; на сервере одна запись.")
