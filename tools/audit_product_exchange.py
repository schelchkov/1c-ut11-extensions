#!/usr/bin/env python3
"""Read-only checks against actual UT source; does not execute/compile BSL."""
import argparse
import hashlib
import json
from pathlib import Path
import re
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/product-content-exchange"
MD = {"m": "http://v8.1c.ru/8.3/MDClasses"}
LF = {"f": "http://v8.1c.ru/8.3/xcf/logform"}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--reference", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    checks = []
    def check(condition, description):
        if not condition:
            raise RuntimeError(description)
        checks.append(description)
    for file in (SOURCE / "designer").rglob("*.xml"):
        ET.parse(file)
    checks.append("XML корректен как XML; соответствие схеме платформы не проверено")
    object_text = (SOURCE / "modules/ObjectModule.bsl").read_text()
    form_text = (SOURCE / "modules/FormModule.bsl").read_text()
    mirror = SOURCE / "designer/КТ_ОбменКарточками"
    check((mirror / "Ext/ObjectModule.bsl").read_text() == object_text, "Модуль объекта совпадает с поставкой XML")
    check((mirror / "Forms/Форма/Ext/Form/Module.bsl").read_text() == form_text, "Модуль формы совпадает с поставкой XML")
    form = ET.parse(mirror / "Forms/Форма/Ext/Form.xml").getroot()
    procedures = set(re.findall(r"(?mi)^(?:Процедура|Функция)\s+(\w+)", form_text))
    all_names = set(re.findall(r"(?mi)^(?:Процедура|Функция)\s+(\w+)", object_text + "\n" + form_text))
    reserved = {"возврат", "если", "иначе", "тогда", "пока", "цикл", "процедура", "функция", "перем", "попытка", "исключение", "для"}
    check(not {x.casefold() for x in all_names} & reserved, "Имена процедур не являются ключевыми словами BSL")
    actions = [element.text for element in form.findall(".//f:Command/f:Action", LF)]
    check(all(action in procedures for action in actions), "Все команды формы имеют обработчики")
    names = {x.get("name") for x in form.findall("f:Attributes/f:Attribute", LF)}
    check({"Объект", "ТекстПакета", "РезультатJSON", "Журнал"} <= names, "Реквизиты формы объявлены")
    metadata = ET.parse(args.reference / "Catalogs/Номенклатура.xml").getroot()
    attributes = {x.text for x in metadata.findall(".//m:Attribute/m:Properties/m:Name", MD)}
    required = {"Артикул", "Марка", "Производитель", "СтранаПроисхождения", "Описание", "ФайлКартинки", "ЕдиницаИзмерения"}
    check(required <= attributes, "Поля номенклатуры существуют в XML УТ 11.5.12.64")
    for catalog in ["Марки", "Производители", "СтраныМира", "НоменклатураПрисоединенныеФайлы"]:
        check((args.reference / f"Catalogs/{catalog}.xml").exists(), f"Есть справочник {catalog}")
    api = {
        "РаботаСФайлами": ["ПараметрыДобавленияФайла", "ДобавитьФайл", "ДвоичныеДанныеФайла"],
        "Пользователи": ["АвторизованныйПользователь"],
        "ФайловаяСистемаКлиент": ["ЗагрузитьФайл", "ПараметрыЗагрузкиФайла", "СохранитьФайл"],
    }
    for module, functions in api.items():
        module_text = (args.reference / f"CommonModules/{module}/Ext/Module.bsl").read_text(encoding="utf-8-sig")
        for name in functions:
            pattern = rf"(?ms)^(?:Функция|Процедура)\s+{re.escape(name)}\s*\([^)]*\)\s*Экспорт"
            check(re.search(pattern, module_text) is not None, f"Проверен экспортный метод {module}.{name}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps({
        "status": "static_checks_passed",
        "checks": checks,
        "bsl_compiled": False,
        "epf_built": False,
        "tested_in_1c": False,
        "sha256": {name: hashlib.sha256((SOURCE / "modules" / name).read_bytes()).hexdigest()
                   for name in ["ObjectModule.bsl", "FormModule.bsl"]},
    }, ensure_ascii=False, indent=2))
    print(f"Статических проверок: {len(checks)}. Исполнение и синтаксис BSL в 1С не проверены.")

if __name__ == "__main__":
    main()
