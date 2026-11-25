#!/usr/bin/env python3
"""Static contracts only; does not compile BSL or claim a usable CFE."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/product-cards-extension"
MD = {"m": "http://v8.1c.ru/8.3/MDClasses"}
LF = {"f": "http://v8.1c.ru/8.3/xcf/logform"}
RN = {"r": "http://v8.1c.ru/8.2/roles"}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--reference", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="cards-contracts-") as folder:
        original = Path(folder) / "exchange.json"
        subprocess.run(["/usr/bin/python3", str(ROOT / "tools/audit_product_exchange.py"),
                        "--reference", str(args.reference), "--output", str(original)], check=True)
        checks = json.loads(original.read_text())["checks"]
    def check(value, message):
        if not value:
            raise RuntimeError(message)
        checks.append(message)
    designer = SOURCE / "designer"
    xml = list(designer.rglob("*.xml"))
    for path in xml:
        ET.parse(path)
    check(len(xml) >= 8, "XML расширения разбирается; соответствие XSD платформой еще не проверено")
    config = ET.parse(designer / "Configuration.xml").getroot()
    props = config.find("m:Configuration/m:Properties", MD)
    expected = {"Name": "КТ_КарточкиТоваров", "NamePrefix": "КТ_", "Version": "0.1.1",
                "ConfigurationExtensionPurpose": "Customization",
                "ConfigurationExtensionCompatibilityMode": "Version8_3_17"}
    check(all(props.find("m:" + key, MD).text == value for key, value in expected.items()),
          "Имя, версия, префикс и совместимость расширения заданы")
    children = config.find("m:Configuration/m:ChildObjects", MD)
    check({x.tag.split("}")[-1] for x in children} == {"Language", "Subsystem", "Role", "CommonCommand", "DataProcessor"},
          "Нет собственных данных, подписок, перехватов и заимствований типовых форм")
    language = ET.parse(designer / "Languages/Русский.xml").getroot()
    reference_language = ET.parse(args.reference / "Languages/Русский.xml").getroot()
    adopted = language.find(".//m:ExtendedConfigurationObject", MD).text
    check(adopted == reference_language.find("m:Language", MD).get("uuid"),
          "UUID заимствованного русского языка совпадает с целевой УТ")
    processor = designer / "DataProcessors/КТ_ОбменКарточками"
    object_text = (processor / "Ext/ObjectModule.bsl").read_text(encoding="utf-8-sig").strip()
    form_text = (processor / "Forms/Форма/Ext/Form/Module.bsl").read_text(encoding="utf-8-sig").strip()
    original = ROOT / "src/product-content-exchange/modules"
    check(object_text == (original / "ObjectModule.bsl").read_text().strip().replace(
        "Внешняя обработка КТ_ОбменКарточками.", "Обработка расширения КТ_ОбменКарточками."),
        "Движок обмена расширения соответствует общему исходнику")
    check(form_text == (original / "FormModule.bsl").read_text().strip(), "Модуль формы соответствует общему исходнику обмена")
    choose = re.search(r"Процедура КТ_ВыбратьПакет\(Команда\)(.*?)КонецПроцедуры", form_text, re.S)
    check(choose and "НачатьПомещениеФайлаНаСервер(" in choose[1] and "ФайловаяСистемаКлиент." not in choose[1],
          "Выбор пакета вызывает диалог платформы напрямую, без цепочки загрузки БСП")
    callback = re.search(r"Процедура ПослеВыбораПакета\([^)]*\) Экспорт(.*?)КонецПроцедуры", form_text, re.S)
    check(callback and "ПомещенныйФайл.ПомещениеФайлаОтменено" in callback[1]
          and "ПрочитатьНаСервере(ПомещенныйФайл.Адрес)" in callback[1] and ".Хранение" not in callback[1],
          "Обработчик учитывает отмену и использует адрес результата платформы")
    form = ET.parse(processor / "Forms/Форма/Ext/Form.xml").getroot()
    check(form.find("f:Attributes/f:Attribute/f:Type/{http://v8.1c.ru/8.1/data/core}Type", LF).text
          == "cfg:DataProcessorObject.КТ_ОбменКарточками", "Главный реквизит формы имеет тип объекта обработки расширения")
    check("ExternalDataProcessor" not in (processor / "Forms/Форма/Ext/Form.xml").read_text(),
          "В расширении нет ссылок на внешний тип EPF")
    rights = ET.parse(designer / "Roles/КТ_ИспользованиеОбмена/Ext/Rights.xml").getroot()
    granted = {item.find("r:name", RN).text: {
        value.find("r:name", RN).text for value in item.findall("r:right", RN)
        if value.find("r:value", RN).text == "true"
    } for item in rights.findall("r:object", RN)}
    platform_rights = {"MainWindowModeNormal", "MainWindowModeWorkplace", "MainWindowModeEmbeddedWorkplace",
                       "MainWindowModeFullscreenWorkplace", "MainWindowModeKiosk", "AnalyticsSystemClient"}
    configuration_rights = platform_rights if (designer / "ConfigDumpInfo.xml").is_file() else {"MainWindowModeNormal"}
    check(granted == {"Configuration.КТ_КарточкиТоваров": configuration_rights,
                      "Subsystem.КТ_КарточкиТоваров": {"View"},
                      "CommonCommand.КТ_ОткрытьОбменКарточками": {"View"},
                      "DataProcessor.КТ_ОбменКарточками": {"Use", "View"}},
          "Роль открывает только собственный интерфейс и не расширяет права на данные УТ")
    check(rights.find("r:setForNewObjects", RN).text == "false", "Права на будущие объекты не выдаются автоматически")
    all_bsl = "\n".join(path.read_text() for path in designer.rglob("*.bsl"))
    check("УстановитьПривилегированныйРежим" not in all_bsl and "&Вместо" not in all_bsl,
          "Нет включения привилегий и замены типовых методов")
    script = (SOURCE / "build-test.ps1").read_text(encoding="utf-8-sig")
    check("'/UpdateDBCfg'" not in script and "'/LoadCfg'" not in script and script.count("'-Extension'") == 3,
          "Сборка адресует только именованное расширение без обновления основной конфигурации")
    check("'-ThinClient'" in script and "'-Server'" in script and "Start-Process" in script and "-Wait" in script,
          "Скрипт ожидает Конфигуратор и запрашивает контроль в двух целевых контекстах")
    hashes = {str(path.relative_to(SOURCE)): hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()
              for path in designer.rglob("*") if path.is_file()}
    report = {"status": "static_contracts_passed", "checks": checks, "checks_count": len(checks),
              "extension_version": expected["Version"], "cfe_built": False, "bsl_compiled": False,
              "applicability_checked": False, "tested_in_1c": False, "sha256": hashes}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print("Статических проверок:", len(checks), "CFE/компиляция/база не проверены.")

if __name__ == "__main__":
    main()
