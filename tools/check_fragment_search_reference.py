#!/usr/bin/env python3
"""Check fragment-search source contracts against UT XML. Does NOT compile BSL."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

from check_quick_label_printing_reference import check_blocks, require


MD = {"m": "http://v8.1c.ru/8.3/MDClasses"}
FORM = {"f": "http://v8.1c.ru/8.3/xcf/logform"}
PICKER = "DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/Form"
SERVER = "CommonModules/ПодборТоваровСервер/Ext/Module.bsl"


def method(source, name):
    match = re.search(
        r"^(Процедура|Функция)\s+" + re.escape(name) + r"\(([^)]*)\)([^\r\n]*)",
        source, re.M)
    require(match is not None, "Missing routine: " + name)
    params = [p.strip().removeprefix("Знач ").split("=")[0].strip()
              for p in match[2].split(",") if p.strip()]
    return {"kind": match[1], "parameters": params, "export": "Экспорт" in match[3]}


def check(reference, project):
    hashes = {}

    def read(relative):
        path = reference / relative
        hashes[relative] = hashlib.sha256(path.read_bytes()).hexdigest()
        return path.read_text(encoding="utf-8-sig")

    config = ET.fromstring(read("Configuration.xml")).find("m:Configuration/m:Properties", MD)
    require(config.findtext("m:Version", namespaces=MD) == "11.5.12.64", "Wrong UT version")
    require(config.findtext("m:CompatibilityMode", namespaces=MD) == "Version8_3_17", "Wrong compatibility")
    base_server = read(SERVER)
    base_form = read(PICKER + "/Module.bsl")
    form = ET.fromstring(read(PICKER + ".xml"))
    elements = {e.get("name") for e in form.findall(".//f:ChildItems//*", FORM)}
    for name in ("РасширенныйПоискНоменклатура", "СтрокаПоискаНоменклатура",
                 "НайтиНоменклатуруПоТочномуСоответствию"):
        require(name in elements, "Missing form element: " + name)
    attrs = {e.get("name") for e in form.findall("f:Attributes/f:Attribute", FORM)}
    require("СтрокаПоискаНоменклатура" in attrs, "Missing search attribute")
    require("Параметры.Документ" in base_form and 'Свойство("АвтоТест")' in base_form,
            "Form initialization contract changed")

    nom = ET.fromstring(read("Catalogs/Номенклатура.xml"))
    require(nom.find("m:Catalog/m:Properties/m:DescriptionLength", MD) is not None,
            "Catalog description contract missing")
    read("Catalogs/РабочиеМеста.xml")
    read("Documents/ЧекККМ.xml")
    read("Documents/ЧекККМ/Forms/ФормаДокументаРМК.xml")
    rmk = read("Documents/ЧекККМ/Forms/ФормаДокументаРМК/Ext/Form/Module.bsl")
    require('ОткрытьФорму("Обработка.ПодборТоваровВДокументПродажи.Форма", ПараметрыФормы, ЭтотОбъект' in rmk,
            "RMK picker owner contract changed")
    equipment = read("CommonModules/МенеджерОборудованияВызовСервера/Ext/Module.bsl")
    require(method(equipment, "РабочееМестоКлиента")["export"], "Workstation getter not exported")
    require("Возврат ПараметрыСеанса.РабочееМестоКлиента;" in equipment,
            "Workstation getter contract changed")

    root = project / "src/fragment-search"
    bindings = []
    for relative, base in (("forms/ПодборТоваровВДокументПродажи.Форма.bsl", base_form),
                           ("modules/ПодборТоваровСервер.bsl", base_server)):
        source = (root / relative).read_text(encoding="utf-8-sig")
        check_blocks(source, relative)
        for hook in re.finditer(r'&(Перед|После|Вместо)\("([^\"]+)"\)\s*'
                                r'(Процедура|Функция)\s+(\w+)\(', source):
            original, extension = method(base, hook[2]), method(source, hook[4])
            require(original["parameters"] == extension["parameters"], "Hook parameters differ: " + hook[2])
            require(original["kind"] == extension["kind"], "Hook routine kind differs: " + hook[2])
            require(original["kind"] != "Функция" or hook[1] == "Вместо",
                    "Only Instead function hooks are supported by this candidate")
            bindings.append({"target": hook[2], "hook": hook[1], "signature": original})
        require("УстановитьПривилегированныйРежим" not in source, "Search/form must not elevate privileges")

    require(len(bindings) == 5, "Unexpected hook count")
    for name in ("ОписаниеОбластиПоиска", "ЗамаскироватьСпецсимволыПодобия",
                 "РезультатНеполнотекстовогоПоиска", "МаксимальноеКоличествоЭлементовПоиска"):
        method(base_server, name)
    require("Возврат 500;" in base_server, "Recheck native result limit")
    for contract in ("ДополнительныеУсловия", "ДополнительныеПараметры",
                     "ПараметрыЗапросаПоискаПоОбласти", "999", "ВыполнитьПакет()"):
        require(contract in base_server, "Missing native query contract: " + contract)

    source = (root / "modules/ПодборТоваровСервер.bsl").read_text()
    require(source.count("ПродолжитьВызов(") == 3, "Recheck native fallback paths")
    require("ВЫБРАТЬ РАЗРЕШЕННЫЕ ПЕРВЫЕ 999" in source, "Missing permissions/limit query clause")
    require('ЗамаскироватьСпецсимволыПодобия(Фрагмент)' in source, "Missing LIKE escaping")
    require(".Наименование ПОДОБНО &" in source, "Wrong search field")
    for forbidden in (".Артикул", ".НаименованиеПолное", ".Штрихкод", ".Записать("):
        require(forbidden not in source, "Unexpected search/data mutation: " + forbidden)

    settings_path = root / "modules/ПФ_НастройкиРабочегоМестаСервер.bsl"
    settings = settings_path.read_text()
    check_blocks(settings, str(settings_path.relative_to(project)))
    require(method(settings, "Загрузить")["parameters"] == [], "Settings load takes arbitrary input")
    require(method(settings, "Сохранить")["parameters"] == ["ПоискПоФрагментам", "ОжидаемыйКлючРабочегоМеста"],
            "Settings save API changed")
    require("Новый Запрос" not in settings and "Выполнить(" not in settings,
            "Settings module must not query business data")
    require("УстановитьПривилегированныйРежим" not in settings, "Settings module must not elevate privileges")
    require('ТипЗнч(ПоискПоФрагментам) <> Тип("Булево")' in settings, "Missing Boolean input guard")
    require("КлючРабочегоМеста <> ОжидаемыйКлючРабочегоМеста" in settings, "Missing workstation change guard")
    require(settings.count("РегистрыСведений.ПФ_НастройкиРабочихМест.СоздатьМенеджерЗаписи()") == 2,
            "Settings must use the extension's independent register")
    require("Запись.Прочитать();" in settings and "Запись.Выбран()" in settings,
            "Missing absent-record handling")
    require("Запись.РабочееМесто = РабочееМесто;" in settings and "Запись.Записать();" in settings,
            "Missing per-workstation record write")
    form_source = (root / "forms/ПодборТоваровВДокументПродажи.Форма.bsl").read_text()
    masked = check_blocks(form_source, "picker")
    require(not re.search(r"(?<![.\w])ПФ_(ЭтоПодборРМК|ПоискПоФрагментам|КлючРабочегоМеста)\b", masked),
            "Dynamic attributes must be accessed through ЭтаФорма")
    require('ВладелецФормы.ИмяФормы <> "Документ.ЧекККМ.Форма.ФормаДокументаРМК"' in form_source,
            "Missing exact RMK owner guard")

    return {"status": "passed", "scope": "Static source contracts and BSL structure only; NOT platform syntax, applicability, query execution or performance.",
            "ut_version": "11.5.12.64", "compatibility": "8.3.17",
            "platform_target_not_executed": "8.3.22.1750", "candidate_bsl_files": 3,
            "hooks": bindings, "reference_sha256": hashes}


if __name__ == "__main__":
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, default=project / "reference/ut-11.5.12.64/Configuration_reference")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    try:
        report = json.dumps(check(args.reference, project), ensure_ascii=False, indent=2) + "\n"
        if args.report:
            args.report.write_text(report, encoding="utf-8")
        print(report, end="")
    except (ValueError, OSError, ET.ParseError, KeyError, AttributeError) as error:
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
