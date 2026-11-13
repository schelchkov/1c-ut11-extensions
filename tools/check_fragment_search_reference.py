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
from check_fragment_search_rights import CONFIGURATION_RIGHTS, RIGHTS_PATH, validate_settings_rights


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
    for forbidden in (".Записать(",):
        require(forbidden not in source, "Unexpected search/data mutation: " + forbidden)

    extension_config = ET.parse(root / "designer/Configuration.xml").getroot().find("m:Configuration", MD)
    version = extension_config.findtext("m:Properties/m:Version", namespaces=MD)
    require(version in {"0.1.0", "0.1.1", "0.1.2"}, "Recheck this version's contracts")
    explicit_rights = validate_settings_rights(root / "designer") if version == "0.1.2" else None
    if explicit_rights and explicit_rights["configuration_permissions"]:
        native_rights = ET.fromstring(read("Roles/ОтчетыКассираККМ/Ext/Rights.xml"))
        rights_ns = {"r": "http://v8.1c.ru/8.2/roles"}
        native_configuration = next(obj for obj in native_rights.findall("r:object", rights_ns)
                                    if obj.findtext("r:name", namespaces=rights_ns) == "Configuration.УправлениеТорговлей")
        native_grants = {right.findtext("r:name", namespaces=rights_ns): right.findtext("r:value", namespaces=rights_ns)
                         for right in native_configuration.findall("r:right", rights_ns)}
        require(all(native_grants.get(name) == "true" for name in CONFIGURATION_RIGHTS),
                "Recheck exported client/window permissions against target UT roles")
    if version in {"0.1.1", "0.1.2"}:
        method(base_server, "ФорматироватьСтрокуПоиска")
        require('Области = ПродолжитьВызов(Форма, ПараметрыПоиска);' in source,
                "Native areas must be obtained before extending name search")
        require('Области = Новый Массив' not in source, "Native areas must not be discarded")
        require('"(" + МаркерНаименования + " ИЛИ ("' in source,
                "Fragments must supplement the native name predicate with OR")
        require('"%" + ЗамаскироватьСпецсимволыПодобия(Форма.СтрокаПоискаНоменклатура) + "%"' in source,
                "Whole-input search must use an escaped parameter")
        require('= СтрСоединить(' not in source, "Do not normalize nonempty article input")
        require('Форма.СтрокаПоискаНоменклатура, Ложь, ПараметрыПоиска.ТочноеСоотвествие' in source,
                "Native SQL areas need escaped non-full-text input")
        for field in ("Наименование", "НаименованиеПолное", "Код", "КодДляПоиска", "Артикул"):
            require("СправочникНоменклатура." + field + " = &УсловиеСравнения" in base_server,
                    "Native whole-input field contract changed: " + field)
        require(base_server.count("СправочникНоменклатура.Наименование = &УсловиеСравнения") == 1,
                "Native name predicate must have one verified anchor")
        require("ШтрихкодыНоменклатуры.Штрихкод = &СтрокаПоискаПоШтрихкоду" in base_server,
                "Native barcode area contract changed")
        article = next((e for e in nom.findall("m:Catalog/m:ChildObjects/m:Attribute", MD)
                        if e.findtext("m:Properties/m:Name", namespaces=MD) == "Артикул"), None)
        require(article is not None, "Native article attribute missing")
        require(article.findtext("m:Properties/m:Type/{http://v8.1c.ru/8.1/data/core}Type", namespaces=MD) == "xs:string",
                "Native article must be a string")

    mappings = {
        "forms/ПодборТоваровВДокументПродажи.Форма.bsl": PICKER + "/Module.bsl",
        "modules/ПодборТоваровСервер.bsl": SERVER,
        "modules/ПФ_НастройкиРабочегоМестаСервер.bsl": "CommonModules/ПФ_НастройкиРабочегоМестаСервер/Ext/Module.bsl",
    }
    for relative, exported in mappings.items():
        text = (root / relative).read_text(encoding="utf-8-sig").splitlines()
        exported_text = (root / "designer" / exported).read_text(encoding="utf-8-sig").splitlines()
        require(text[0].lstrip() == exported_text[0].lstrip() and text[1:] == exported_text[1:],
                "Designer module differs from maintained source: " + relative)
    changed_files = []
    if version in {"0.1.1", "0.1.2"}:
        manifest = json.loads((project / "docs/releases/fragment-search-0.1.0.json").read_text())
        baseline = {row["path"]: row["sha256_git_blob_lf"] for row in manifest["source_files"]}
        files = {p.relative_to(root / "designer").as_posix(): p for p in (root / "designer").rglob("*")
                 if p.is_file() and p.name != ".DS_Store"}
        expected_files = set(baseline) | ({RIGHTS_PATH} if version == "0.1.2" else set())
        require(files.keys() == expected_files, "Unexpected metadata or role file set")
        for relative, path in files.items():
            data = path.read_bytes().replace(b"\r\n", b"\n")
            if relative not in baseline or hashlib.sha256(data).hexdigest() != baseline[relative]:
                changed_files.append(relative)
            if path.suffix == ".xml":
                ET.parse(path)
        expected_changes = {"Configuration.xml", SERVER, PICKER + "/Module.bsl"}
        if version == "0.1.2":
            expected_changes.add(RIGHTS_PATH)
        if "ConfigDumpInfo.xml" in changed_files:
            expected_changes.add("ConfigDumpInfo.xml")
        require(set(changed_files) == expected_changes,
                "Unexpected Designer changes: " + str(changed_files))
        config_bytes = files["Configuration.xml"].read_bytes().replace(b"\r\n", b"\n")
        require(hashlib.sha256(config_bytes.replace(("<Version>" + version + "</Version>").encode(), b"<Version>0.1.0</Version>")).hexdigest()
                == baseline["Configuration.xml"], "Only the version may change in Configuration.xml")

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
            "candidate_version": version, "changed_designer_files": sorted(changed_files),
            "explicit_settings_rights": explicit_rights,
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
