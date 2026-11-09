#!/usr/bin/env python3
"""Check integration contracts against a local UT XML dump; does not compile BSL."""

import argparse
import hashlib
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check(root):
    md = {"m": "http://v8.1c.ru/8.3/MDClasses", "v": "http://v8.1c.ru/8.1/data/core"}
    form_ns = {"f": "http://v8.1c.ru/8.3/xcf/logform"}
    used = []

    def read(relative):
        path = root / relative
        used.append(path)
        return path.read_text(encoding="utf-8-sig")

    cfg = ET.fromstring(read("Configuration.xml"))
    props = cfg.find("m:Configuration/m:Properties", md)
    require(props.findtext("m:Version", namespaces=md) == "11.5.12.64", "Unexpected UT version")
    require(props.findtext("m:CompatibilityMode", namespaces=md) == "Version8_3_17", "Unexpected compatibility mode")

    catalog = ET.fromstring(read("Catalogs/Номенклатура.xml"))
    attributes = {a.findtext("m:Properties/m:Name", namespaces=md): a for a in catalog.findall("m:Catalog/m:ChildObjects/m:Attribute", md)}
    require("Артикул" in attributes and "Марка" in attributes, "Missing article or brand field")
    brand_type = attributes["Марка"].findtext("m:Properties/m:Type/v:Type", namespaces=md)
    require(brand_type == "cfg:CatalogRef.Марки", "Brand reference type changed")
    article_type = attributes["Артикул"].findtext("m:Properties/m:Type/v:Type", namespaces=md)
    require(article_type == "xs:string", "Article is no longer a string")
    brands = ET.fromstring(read("Catalogs/Марки.xml"))
    require(int(brands.findtext("m:Catalog/m:Properties/m:DescriptionLength", namespaces=md)) > 0, "Brand description is missing")
    read("Documents/ЧекККМ.xml")

    base = "DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/"
    form = ET.fromstring(read(base + "Form.xml"))
    require(form.findtext("f:Events/f:Event[@name='OnCreateAtServer']", namespaces=form_ns) == "ПриСозданииНаСервере", "Form creation event changed")
    page = next(e for e in form.iter() if e.get("name") == "НавигацияВидыНоменклатуры")
    children = [e.get("name") for e in page.findall("f:ChildItems/*", form_ns)]
    require(children.index("ВидыНоменклатуры") < children.index("ДеревоОтборов"), "Right panel insertion anchors changed")
    form_source = read(base + "Form/Module.bsl")
    require(re.search(r"Процедура ПриСозданииНаСервере\(Отказ, СтандартнаяОбработка\)", form_source), "Creation handler signature changed")
    client_server = read("CommonModules/ПодборТоваровКлиентСервер/Ext/Module.bsl")
    require("Функция ИмяСпискаНоменклатурыПоВариантуПоиска(Форма) Экспорт" in client_server, "Active list helper is missing")
    for name in ("СписокСтандартныйПоискНоменклатура", "СписокРасширенныйПоискНоменклатура"):
        require(any(e.get("name") == name for e in form.iter()), "Missing list: " + name)
    client = read("CommonModules/ПодборТоваровКлиент/Ext/Module.bsl")
    require("СтрокаТаблицыНоменклатуры.Номенклатура" in client and "СтрокаТаблицыНоменклатуры.ЭтоГруппа" in client, "Current row contract changed")
    browser = read("CommonModules/ФайловаяСистемаКлиент/Ext/Module.bsl")
    require("Процедура ОткрытьНавигационнуюСсылку(НавигационнаяСсылка, Знач Оповещение = Неопределено) Экспорт" in browser, "Browser helper signature changed")
    rmk = read("Documents/ЧекККМ/Forms/ФормаДокументаРМК/Ext/Form/Module.bsl")
    require(re.search(r'Вставить\("Документ",\s+Объект.Ссылка\)', rmk), "RMK document parameter changed")
    require('ОткрытьФорму("Обработка.ПодборТоваровВДокументПродажи.Форма"' in rmk, "RMK uses another selection form")

    print("OK: UT 11.5.12.64 / compatibility 8.3.17; form, fields, layout anchors and helper signatures.")
    print("Reference fingerprints (SHA-256):")
    for path in used:
        print(hashlib.sha256(path.read_bytes()).hexdigest(), path.relative_to(root))
    print("Static reference analysis only. BSL compilation, extension applicability and UI behavior are NOT tested.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, default=Path(__file__).resolve().parents[1] / "reference/ut-11.5.12.64/Configuration_reference")
    args = parser.parse_args()
    try:
        check(args.reference)
    except (ValueError, OSError, ET.ParseError, StopIteration, AttributeError, TypeError) as error:
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
