#!/usr/bin/env python3
"""Check UT source contracts for quick printing. Does NOT compile or execute BSL."""

import argparse
import hashlib
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


MD = {"m": "http://v8.1c.ru/8.3/MDClasses", "v": "http://v8.1c.ru/8.1/data/core"}
FORM = {"f": "http://v8.1c.ru/8.3/xcf/logform"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def mask_bsl(text):
    """Mask comments/strings, preserving line numbers; detect unterminated strings."""
    result = []
    i = 0
    quoted = False
    while i < len(text):
        if not quoted and text[i:i + 2] == "//":
            end = text.find("\n", i)
            end = len(text) if end < 0 else end
            result.append(" " * (end - i))
            i = end
        elif text[i] == '"':
            if quoted and text[i:i + 2] == '""':
                result.append("  ")
                i += 2
            else:
                quoted = not quoted
                result.append(" ")
                i += 1
        else:
            result.append("\n" if text[i] == "\n" else " " if quoted else text[i])
            i += 1
    require(not quoted, "Unterminated BSL string")
    return "".join(result)


def check_blocks(source, name):
    """A structural check only; deliberately not described as a syntax checker."""
    masked = mask_bsl(source)
    stack = []
    opening = {"Процедура": "КонецПроцедуры", "Функция": "КонецФункции",
               "Если": "КонецЕсли", "Для": "КонецЦикла", "Пока": "КонецЦикла",
               "Попытка": "КонецПопытки"}
    token = re.compile(r"^\s*(Процедура|Функция|Если|Для|Пока|Попытка|КонецПроцедуры|КонецФункции|КонецЕсли|КонецЦикла|КонецПопытки)\b")
    for number, line in enumerate(masked.splitlines(), 1):
        match = token.match(line)
        if not match:
            continue
        keyword = match[1]
        if keyword in opening:
            stack.append((opening[keyword], number))
        else:
            require(stack and stack[-1][0] == keyword, f"Unbalanced block: {name}:{number}")
            stack.pop()
    require(not stack, f"Unclosed block in {name}: {stack}")
    names = re.findall(r"^(?:Процедура|Функция)\s+(\w+)\(", masked, re.M)
    require(len(names) == len(set(names)), f"Duplicate routine in {name}")
    return masked


def check(reference, project):
    used = {}

    def read(relative):
        path = reference / relative
        used[relative] = hashlib.sha256(path.read_bytes()).hexdigest()
        return path.read_text(encoding="utf-8-sig")

    def metadata(relative, tag):
        return ET.fromstring(read(relative)).find("m:" + tag, MD)

    def attributes(obj):
        return {a.findtext("m:Properties/m:Name", namespaces=MD)
                for a in obj.findall("m:ChildObjects/m:Attribute", MD)}

    def table_attributes(obj, name):
        table = next(t for t in obj.findall("m:ChildObjects/m:TabularSection", MD)
                     if t.findtext("m:Properties/m:Name", namespaces=MD) == name)
        return attributes(table)

    configuration = metadata("Configuration.xml", "Configuration")
    require(configuration.findtext("m:Properties/m:Version", namespaces=MD) == "11.5.12.64", "UT version differs")
    require(configuration.findtext("m:Properties/m:CompatibilityMode", namespaces=MD) == "Version8_3_17", "Compatibility differs")

    form_paths = {
        "ЧекККМ.ФормаДокументаРМК": "Documents/ЧекККМ/Forms/ФормаДокументаРМК/Ext/",
        "ПодборТоваровВДокументПродажи.Форма": "DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/",
        "ПечатьЭтикетокИЦенников.ФормаТовары": "DataProcessors/ПечатьЭтикетокИЦенников/Forms/ФормаТовары/Ext/",
    }
    base_forms = {}
    base_modules = {}
    extension_modules = {}
    masked_modules = {}
    for name, relative in form_paths.items():
        form = ET.fromstring(read(relative + "Form.xml"))
        base_forms[name] = form
        base = read(relative + "Form/Module.bsl")
        base_modules[name] = base
        require(form.findtext("f:Events/f:Event[@name='OnCreateAtServer']", namespaces=FORM) == "ПриСозданииНаСервере", "Creation event differs: " + name)
        require("Процедура ПриСозданииНаСервере(Отказ, СтандартнаяОбработка)" in base, "Creation signature differs: " + name)
        source = (project / "src/quick-label-printing/forms" / (name + ".bsl")).read_text(encoding="utf-8-sig")
        extension_modules[name] = source
        masked = check_blocks(source, name)
        masked_modules[name] = masked
        require(source.count('&После("ПриСозданииНаСервере")') == 1, "Unexpected hook count: " + name)
        names = {element.get("name") for element in form.iter()}
        for element in re.findall(r"Элементы\.(\w+)", masked):
            require(element in names or element in {"Найти", "Добавить", "Вставить"}, f"Missing base element {element}: {name}")

    document = metadata("Documents/ЧекККМ.xml", "Document")
    selection = metadata("DataProcessors/ПодборТоваровВДокументПродажи.xml", "DataProcessor")
    printing = metadata("DataProcessors/ПечатьЭтикетокИЦенников.xml", "DataProcessor")
    for name, obj in [("ЧекККМ.ФормаДокументаРМК", document),
                      ("ПодборТоваровВДокументПродажи.Форма", selection),
                      ("ПечатьЭтикетокИЦенников.ФормаТовары", printing)]:
        fields = attributes(obj) | {"Товары", "Дата", "Ссылка"}
        for field in re.findall(r"(?<![\w.])Объект\.(\w+)", masked_modules[name]):
            require(field in fields, f"Missing object attribute {field}: {name}")
    require({"Номенклатура", "Характеристика", "Серия", "Упаковка", "Цена"} <= table_attributes(document, "Товары"), "Receipt row contract differs")
    require({"Номенклатура", "Характеристика", "Серия", "Упаковка", "Цена", "ШаблонЦенника", "ШаблонЭтикетки", "КоличествоЦенников", "КоличествоЭтикеток"} <= table_attributes(printing, "Товары"), "Printing row contract differs")

    select_form = base_forms["ПодборТоваровВДокументПродажи.Форма"]
    for name in ("Организация", "Склад", "Дата", "НавигацияПоХарактеристикам", "РежимПодбораБезСуммовыхПараметров"):
        require(select_form.find(f"f:Attributes/f:Attribute[@name='{name}']", FORM) is not None, "Missing selection form attribute: " + name)
    for name in ("СписокСтандартныйПоискНоменклатура", "СписокРасширенныйПоискНоменклатура", "СписокСтандартныйПоискХарактеристики", "СписокРасширенныйПоискХарактеристики"):
        require(any(element.get("name") == name for element in select_form.iter()), "Missing selection table: " + name)
    rmk = base_forms["ЧекККМ.ФормаДокументаРМК"]
    panel = rmk.find("f:ChildItems/f:UsualGroup[@name='ГруппаВерхняяКоманднаяПанель']", FORM)
    require(panel is not None and panel.find("f:ChildItems/f:CommandBar[@name='Еще']", FORM) is not None, "RMK insertion anchor differs")

    helpers = read("CommonModules/ПодборТоваровКлиентСервер/Ext/Module.bsl")
    for name in ("ИмяСпискаНоменклатурыПоВариантуПоиска", "ИмяСпискаХарактеристикПоВариантуПоиска"):
        require(f"Функция {name}(Форма) Экспорт" in helpers, "Missing helper: " + name)
    common = read("CommonModules/ОбщегоНазначенияКлиент/Ext/Module.bsl")
    require("Функция ОбщийМодуль(Имя) Экспорт" in common, "Missing callback module helper")
    rights = read("CommonModules/ПраваПользователяПовтИсп/Ext/Module.bsl")
    require('ПравоДоступа("Просмотр", Метаданные.Обработки.ПечатьЭтикетокИЦенников)' in rights, "Printing permission contract differs")
    require(re.search(r'Вставить\("Документ",\s+Объект.Ссылка\)', base_modules["ЧекККМ.ФормаДокументаРМК"]), "RMK no longer passes receipt reference")

    print_module = base_modules["ПечатьЭтикетокИЦенников.ФормаТовары"]
    for signature in [
        "Процедура ЗаполнитьТаблицуТоваровНаСервере(СохранятьШаблоныИКоличество, ОбновлениеДанныхПоВыбраннымТоварам = Ложь)",
        "Процедура УстановитьРежим(ПараметрРежим)",
        "Процедура ОбновитьШаблоныВлияющиеНаВидимостьЭлементов()",
        "Процедура ОбновитьВидимостьЗависимыхОтШаблонаПолей()",
    ]:
        require(signature in print_module, "Missing native printing method: " + signature)
    for fragment in ['СтруктураДанных.СтруктураДействий', 'СтруктураДанных.Товары', 'Параметры.АдресВХранилище',
                     'СтрокаТЧ.ШаблонЭтикетки', 'СтрокаТЧ.ШаблонЦенника', 'СтрокаТЧ.Выбран',
                     'Справочник.ШаблоныЭтикетокИЦенников.ФормаВыбора']:
        require(fragment in print_module, "Missing native printing contract: " + fragment)

    # Designer now contains a second, received copy of the same five modules.
    # This contract check targets the original templates; the export has its own audit.
    source_root = project / "src/quick-label-printing"
    source_paths = sorted(path for folder in ("forms", "modules")
                          for path in (source_root / folder).glob("*.bsl"))
    require(len(source_paths) == 5, "Expected five source modules")
    for path in source_paths:
        source = path.read_text(encoding="utf-8-sig")
        check_blocks(source, str(path.relative_to(project)))
        refs = re.findall(r'(Справочник|Перечисление)\.(\w+)\.(\w+)', source)
        for kind, name, value in refs:
            folder, tag = ("Catalogs", "Catalog") if kind == "Справочник" else ("Enums", "Enum")
            obj = metadata(f"{folder}/{name}.xml", tag)
            require(obj is not None, "Missing metadata: " + name)
            if kind == "Перечисление" and value != "ПустаяСсылка":
                values = {element.findtext("m:Properties/m:Name", namespaces=MD)
                          for element in obj.findall("m:ChildObjects/m:EnumValue", MD)}
                require(value in values, f"Missing enum value: {name}.{value}")
        for name in re.findall(r'СправочникСсылка\.(\w+)', source):
            require(metadata(f"Catalogs/{name}.xml", "Catalog") is not None, "Missing reference type: " + name)
    templates = metadata("Catalogs/ШаблоныЭтикетокИЦенников.xml", "Catalog")
    require("Назначение" in attributes(templates), "Missing template purpose")

    print("OK: UT 11.5.12.64 / compatibility 8.3.17; three forms, object fields, anchors, helpers and native printing contracts.")
    print("OK: five BSL modules; comments/strings and routine/conditional/loop/try block structure checked.")
    print("Reference SHA-256:")
    for relative, digest in sorted(used.items()):
        print(digest, relative)
    print("Candidate source SHA-256:")
    for path in source_paths:
        print(hashlib.sha256(path.read_bytes()).hexdigest(), path.relative_to(project))
    print("NOT tested: platform syntax/compilation, extension applicability, runtime, permissions, UI or printer output.")


if __name__ == "__main__":
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, default=project / "reference/ut-11.5.12.64/Configuration_reference")
    args = parser.parse_args()
    try:
        check(args.reference, project)
    except (ValueError, OSError, ET.ParseError, StopIteration, AttributeError, TypeError) as error:
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
