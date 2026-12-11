#!/usr/bin/env python3
"""Exercise the demo UI on an emulator only. --reset-demo clears this test app."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
import xml.etree.ElementTree as ET

PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--serial", default="emulator-5560")
parser.add_argument("--adb")
parser.add_argument("--output", type=Path, default=PROJECT / "local/ui-smoke")
parser.add_argument("--reset-demo", action="store_true")
args = parser.parse_args()
if not args.serial.startswith("emulator-"):
    parser.error("Этот сценарий разрешен только для эмулятора.")
tools = next((p / "local/android-tools" for p in PROJECT.parents if (p / "local/android-tools/sdk/platform-tools/adb").is_file()), None)
adb_path = args.adb or (str(tools / "sdk/platform-tools/adb") if tools else shutil.which("adb"))
if not adb_path:
    parser.error("adb не найден")
env = os.environ.copy()
if tools:
    env["ANDROID_USER_HOME"] = str(tools / "android-user")
adb = [adb_path, "-s", args.serial]
output = args.output.resolve(); output.mkdir(parents=True, exist_ok=True)
PACKAGE = "ru.schelchkov.stocktaking.debug"
checks = []


def run(*command, binary=False):
    result = subprocess.run(adb + list(command), env=env, capture_output=True, timeout=30, check=True)
    return result.stdout if binary else result.stdout.decode("utf-8", errors="replace")


def dump():
    run("shell", "uiautomator", "dump", "/sdcard/tsd-ui-smoke.xml")
    return ET.fromstring(run("shell", "cat", "/sdcard/tsd-ui-smoke.xml"))


def texts(root):
    return "\n".join(node.get("text", "") for node in root.iter("node"))


def wait_for(expected):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        root = dump()
        if expected in texts(root):
            return root
        time.sleep(.2)
    raise AssertionError("Не появился текст: " + expected + "\n" + texts(root))


def node(root, text=None, class_name=None):
    for item in root.iter("node"):
        if text is not None and item.get("text", "").casefold() != text.casefold():
            continue
        if class_name is not None and item.get("class") != class_name:
            continue
        return item
    raise AssertionError("Элемент не найден: " + str((text, class_name)))


def bounds(item):
    return list(map(int, re.findall(r"\d+", item.attrib["bounds"])))


def click(root, text):
    x1, y1, x2, y2 = bounds(node(root, text=text))
    if x2 <= x1 or y2 <= y1:
        raise AssertionError("Элемент вне экрана: " + text)
    run("shell", "input", "tap", str((x1+x2)//2), str((y1+y2)//2))


def screenshot(name):
    (output / name).write_bytes(run("exec-out", "screencap", "-p", binary=True))


def check(condition, name):
    if not condition:
        raise AssertionError(name)
    checks.append(name)


if args.reset_demo:
    run("shell", "pm", "clear", PACKAGE)
run("shell", "input", "keyevent", "KEYCODE_WAKEUP")
run("shell", "wm", "dismiss-keyguard")
run("shell", "am", "start", "-W", "-n", PACKAGE + "/ru.schelchkov.stocktaking.MainActivity")
screen = wait_for("Проверено 0 / 10000")
fact = node(screen, class_name="android.widget.EditText")
day_action = node(screen, text="Завершить день")
check("Сохранить и далее" not in texts(screen), "Экранная кнопка сохранения убрана")
check(fact.get("enabled") == "false", "До сканирования количество закрыто")
run("shell", "input", "keyevent", "KEYCODE_9", "KEYCODE_NUMPAD_9")
check(node(dump(), class_name="android.widget.EditText").get("text", "") in ("", "Подтвердите товар"),
      "Физические цифры не обходят блокировку до сканирования")
check(0 < bounds(fact)[1] < bounds(fact)[3] <= bounds(day_action)[1], "Количество целиком видно без прокрутки")
screenshot("screen-locked.png")
run("shell", "am", "broadcast", "-a", "android.intent.ACTION_DECODE_DATA", "--es", "barcode_string", "4600000000015")
screen = wait_for("✓ 4600000000015")
check(node(screen, class_name="android.widget.EditText").get("enabled") == "true", "Intent аппаратного сканирования разблокировал факт")
run("shell", "input", "keyevent", "KEYCODE_TAB")
check(node(dump(), class_name="android.widget.EditText").get("focused") == "false", "Проверяется ввод при фокусе вне поля")
run("shell", "input", "keyevent", "KEYCODE_2", "KEYCODE_NUMPAD_DOT", "KEYCODE_NUMPAD_3", "KEYCODE_NUMPAD_7", "KEYCODE_NUMPAD_5")
screen = wait_for("2.375")
check(node(screen, class_name="android.widget.EditText").get("focused") == "true", "Физические цифры возвращают фокус полю")
run("shell", "input", "keyevent", "KEYCODE_NUMPAD_9", "KEYCODE_DEL")
screen = wait_for("2.375")
check(node(screen, class_name="android.widget.EditText").get("text") == "2.375", "Удаление физической клавишей без дублирования цифр")
screenshot("screen-counting.png")
run("shell", "input", "keyevent", "KEYCODE_NUMPAD_ENTER", "KEYCODE_ENTER")
screen = wait_for("Проверено 1 / 10000")
check("Позиция 2" in texts(screen), "После сохранения следующая позиция")
check("Отложенные позиции" not in texts(screen), "Повтор Enter не открыл меню")
check(node(screen, class_name="android.widget.EditText").get("enabled") == "false", "Следующий товар требует нового сканирования")
run("shell", "am", "force-stop", PACKAGE)
run("shell", "am", "start", "-W", "-n", PACKAGE + "/ru.schelchkov.stocktaking.MainActivity")
screen = wait_for("Проверено 1 / 10000")
check("Позиция 2" in texts(screen), "Полное закрытие приложения не потеряло позицию")
click(screen, "Отложить")
screen = wait_for("Товар не найден"); click(screen, "Товар не найден")
screen = wait_for("отложено 1")
check("Позиция 3" in texts(screen), "Отложенный товар пропущен без фиктивного нуля")
click(screen, "Меню"); screen = wait_for("Отложенные позиции"); click(screen, "Отложенные позиции")
screen = wait_for("2. Антифриз учебный 00002"); click(screen, "2. Антифриз учебный 00002")
screen = wait_for("Позиция 2")
check("отложено 1" in texts(screen), "Отложенная позиция доступна повторно")
click(screen, "Завершить день"); screen = wait_for("Завершить учебный день?"); click(screen, "Завершить")
screen = wait_for("Дневная часть завершена")
check("Сохранить акт CSV" in texts(screen), "Акт доступен после закрытия дня")
screenshot("screen-day-closed.png")
click(screen, "Продолжить ревизию")
screen = wait_for("Позиция 2")
check("Проверено 1 / 10000" in texts(screen) and "отложено 1" in texts(screen), "Следующий день продолжает выбранную отложенную позицию")
screenshot("screen-resumed.png")
click(screen, "Меню"); screen = wait_for("Начать ревизию сначала"); click(screen, "Начать ревизию сначала")
screen = wait_for("Подтверждение 1 из 2")
screenshot("screen-restart-first.png")
click(screen, "Отмена"); screen = wait_for("Проверено 1 / 10000")
check("Позиция 2" in texts(screen), "Отмена первого подтверждения сохраняет прогресс")
click(screen, "Меню"); screen = wait_for("Начать ревизию сначала"); click(screen, "Начать ревизию сначала")
screen = wait_for("Подтверждение 1 из 2"); click(screen, "Далее")
screen = wait_for("Подтверждение 2 из 2")
screenshot("screen-restart-second.png")
click(screen, "Отмена"); screen = wait_for("Проверено 1 / 10000")
check("Позиция 2" in texts(screen), "Отмена второго подтверждения сохраняет прогресс")
click(screen, "Меню"); screen = wait_for("Начать ревизию сначала"); click(screen, "Начать ревизию сначала")
screen = wait_for("Подтверждение 1 из 2"); click(screen, "Далее")
screen = wait_for("Подтверждение 2 из 2"); click(screen, "Начать сначала")
screen = wait_for("Проверено 0 / 10000")
check("Позиция 1" in texts(screen) and "отложено 0" in texts(screen), "После двух подтверждений новый круг с первой позиции")
check(node(screen, class_name="android.widget.EditText").get("enabled") == "false", "После начала заново требуется новый штрихкод")
check("Сохранить и далее" not in texts(screen), "Сохранение остаётся на ENT после нового круга")
screenshot("screen-restarted.png")
click(screen, "Отложить"); screen = wait_for("Нет доступного штрихкода"); click(screen, "Нет доступного штрихкода")
screen = wait_for("Пересчёт без штрихкода")
check("Антифриз учебный 00001" in texts(screen), "В ручном подтверждении виден текущий товар")
check(all(0 < bounds(node(screen, text=label))[1] < bounds(node(screen, text=label))[3] <= 728
          for label in ("Подтвердить", "Отложить", "Отмена")), "Все три действия ручного подтверждения видны на 480×800")
screenshot("screen-manual-confirmation.png")
click(screen, "Отмена"); screen = wait_for("Проверено 0 / 10000")
check(node(screen, class_name="android.widget.EditText").get("enabled") == "false", "Отмена ручного подтверждения не открывает ввод")
click(screen, "Отложить"); screen = wait_for("Нет доступного штрихкода"); click(screen, "Нет доступного штрихкода")
screen = wait_for("Пересчёт без штрихкода"); click(screen, "Подтвердить")
screen = wait_for("✓ Без штрихкода")
check(node(screen, class_name="android.widget.EditText").get("enabled") == "true", "Ручное подтверждение открывает факт")
run("shell", "input", "keyevent", "KEYCODE_1", "KEYCODE_PERIOD", "KEYCODE_5")
screen = wait_for("1.5"); screenshot("screen-manual-count.png")
run("shell", "input", "keyevent", "KEYCODE_ENTER")
screen = wait_for("Проверено 1 / 10000")
check("Позиция 2" in texts(screen) and "отложено 0" in texts(screen), "Ручной факт сохранён по ENT и включён в проверенные")
click(screen, "Меню"); screen = wait_for("Ввести факт без штрихкода"); click(screen, "Ввести факт без штрихкода")
screen = wait_for("Пересчёт без штрихкода"); click(screen, "Отложить")
screen = wait_for("отложено 1")
check("Позиция 3" in texts(screen), "Из ручного подтверждения можно отложить без фиктивного факта")
click(screen, "Меню"); screen = wait_for("Отложенные позиции"); click(screen, "Отложенные позиции")
screen = wait_for("2. Антифриз учебный 00002"); click(screen, "2. Антифриз учебный 00002")
screen = wait_for("Позиция 2")
click(screen, "Меню"); screen = wait_for("Ввести факт без штрихкода"); click(screen, "Ввести факт без штрихкода")
screen = wait_for("Пересчёт без штрихкода"); click(screen, "Подтвердить")
screen = wait_for("✓ Без штрихкода")
run("shell", "input", "keyevent", "KEYCODE_0", "KEYCODE_ENTER")
screen = wait_for("Проверено 2 / 10000")
check("отложено 0" in texts(screen), "Ручной ноль сохранён и убрал товар из отложенных")
click(screen, "Завершить день"); screen = wait_for("Завершить учебный день?"); click(screen, "Завершить")
screen = wait_for("Дневная часть завершена")
check("Сохранить акт CSV" in texts(screen), "День с ручными фактами закрывается с актом")
screenshot("screen-manual-day-closed.png")
(output / "ui-results.json").write_text(json.dumps({"status": "passed", "checks": checks, "device": args.serial, "screen": "480x800 / Android 11"}, ensure_ascii=False, indent=2) + "\n")
print("UI checks passed:", len(checks))
print("Материалы:", output)
