#!/usr/bin/env python3
"""Generate an extension XML candidate from verified project templates; no CFE build."""
import argparse
from pathlib import Path
from uuid import UUID, uuid5
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "src/product-cards-extension/designer"
EXCHANGE = ROOT / "src/product-content-exchange"
NAME = "КТ_КарточкиТоваров"
PROCESSOR = "КТ_ОбменКарточками"
ROLE = "КТ_ИспользованиеОбмена"
COMMAND = "КТ_ОткрытьОбменКарточками"
SPACE = UUID("7a1bb5fd-221b-45a6-bf86-4db438155d13")
NS = {
    "m": "http://v8.1c.ru/8.3/MDClasses",
    "v8": "http://v8.1c.ru/8.1/data/core",
    "xr": "http://v8.1c.ru/8.3/xcf/readable",
    "app": "http://v8.1c.ru/8.2/managed-application/core",
    "cfg": "http://v8.1c.ru/8.1/data/enterprise/current-config",
    "xs": "http://www.w3.org/2001/XMLSchema",
    "xsi": "http://www.w3.org/2001/XMLSchema-instance",
}
for prefix, uri in NS.items():
    ET.register_namespace("" if prefix == "m" else prefix, uri)

def uid(name):
    return str(uuid5(SPACE, name))

def tag(name):
    return "{" + NS["m"] + "}" + name

def write_xml(path, root):
    data = ET.tostring(root, encoding="unicode")
    # Some prefixes appear only inside typed string values, which ElementTree
    # cannot discover. Keep these explicit just as in Designer exports.
    for prefix in ("app", "cfg", "xr", "v8", "xs", "xsi"):
        if "xmlns:" + prefix + "=" not in data:
            end = data.index(" ")
            data = data[:end] + ' xmlns:' + prefix + '="' + NS[prefix] + '"' + data[end:]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('<?xml version="1.0" encoding="UTF-8"?>\n' + data + "\n", encoding="utf-8")

def text(properties, name, value):
    element = properties.find(tag(name))
    if element is None:
        element = ET.SubElement(properties, tag(name))
    element.text = value
    return element

def synonym(properties, value):
    element = properties.find(tag("Synonym"))
    if element is None:
        element = ET.SubElement(properties, tag("Synonym"))
    element.clear()
    item = ET.SubElement(element, "{" + NS["v8"] + "}item")
    ET.SubElement(item, "{" + NS["v8"] + "}lang").text = "ru"
    ET.SubElement(item, "{" + NS["v8"] + "}content").text = value

def main():
    global OUT
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=OUT)
    OUT = parser.parse_args().output.resolve()
    if (OUT / "ConfigDumpInfo.xml").exists():
        parser.error("Use --output with a separate directory to preserve the Designer export.")
    # This is a candidate of the same complete workflow as the Mac helper.
    # No base forms/methods are intercepted.
    root = ET.parse(ROOT / "src/product-cards-extension/templates/Configuration.xml").getroot()
    config = root.find(tag("Configuration"))
    config.set("uuid", uid("configuration"))
    for i, element in enumerate(config.findall(".//xr:ObjectId", NS)):
        element.text = uid("internal-" + str(i))
    properties = config.find(tag("Properties"))
    for name, value in {
        "Name": NAME, "NamePrefix": "КТ_", "Version": "0.1.1",
        "ConfigurationExtensionPurpose": "Customization",
        "ConfigurationExtensionCompatibilityMode": "Version8_3_17",
    }.items():
        text(properties, name, value)
    synonym(properties, "Карточки товаров — обмен с помощником")
    text(properties, "Comment", "Кандидат 0.1.1. Исправление выбора пакета.")
    default_roles = properties.find(tag("DefaultRoles"))
    default_roles.clear()
    ET.SubElement(default_roles, "{" + NS["xr"] + "}Item",
                  {"{" + NS["xsi"] + "}type": "xr:MDObjectRef"}).text = "Role." + ROLE
    children = config.find(tag("ChildObjects"))
    children.clear()
    for kind, name in [("Language", "Русский"), ("Subsystem", NAME), ("Role", ROLE),
                       ("CommonCommand", COMMAND), ("DataProcessor", PROCESSOR)]:
        ET.SubElement(children, tag(kind)).text = name
    write_xml(OUT / "Configuration.xml", root)

    language = ET.parse(ROOT / "src/product-cards-extension/templates/Русский.xml").getroot()
    language.find(tag("Language")).set("uuid", uid("language"))
    write_xml(OUT / "Languages/Русский.xml", language)

    # Forms and exchange code share their source with the previous EPF candidate.
    processor = ET.parse(EXCHANGE / ("designer/" + PROCESSOR + ".xml")).getroot()
    node = processor.find(tag("ExternalDataProcessor"))
    node.tag = tag("DataProcessor")
    node.set("uuid", uid("processor"))
    info = node.find(tag("InternalInfo"))
    info.clear()
    for category in ("Object", "Manager"):
        generated = ET.SubElement(info, "{" + NS["xr"] + "}GeneratedType",
                                  {"name": "DataProcessor" + category + "." + PROCESSOR, "category": category})
        ET.SubElement(generated, "{" + NS["xr"] + "}TypeId").text = uid("type-" + category)
        ET.SubElement(generated, "{" + NS["xr"] + "}ValueId").text = uid("value-" + category)
    properties = node.find(tag("Properties"))
    text(properties, "DefaultForm", "DataProcessor." + PROCESSOR + ".Form.Форма")
    text(properties, "Comment", "Обмен с помощником macOS; формат JSON 1.")
    # Maintain the actual DataProcessor property order used by target UT XML.
    use_commands = ET.Element(tag("UseStandardCommands"))
    use_commands.text = "false"
    properties.insert(3, use_commands)
    for name in ("IncludeHelpInContents", "ExtendedPresentation", "Explanation"):
        text(properties, name, "false" if name == "IncludeHelpInContents" else None)
    write_xml(OUT / ("DataProcessors/" + PROCESSOR + ".xml"), processor)
    form = ET.parse(EXCHANGE / ("designer/" + PROCESSOR + "/Forms/Форма.xml")).getroot()
    form.find(tag("Form")).set("uuid", uid("form"))
    write_xml(OUT / ("DataProcessors/" + PROCESSOR + "/Forms/Форма.xml"), form)
    form_dir = OUT / ("DataProcessors/" + PROCESSOR + "/Forms/Форма/Ext")
    form_dir.mkdir(parents=True, exist_ok=True)
    source_form = EXCHANGE / ("designer/" + PROCESSOR + "/Forms/Форма/Ext/Form.xml")
    (form_dir / "Form.xml").write_text(source_form.read_text().replace("ExternalDataProcessorObject.", "DataProcessorObject."))
    for source, target in [
        (EXCHANGE / "modules/ObjectModule.bsl", OUT / ("DataProcessors/" + PROCESSOR + "/Ext/ObjectModule.bsl")),
        (EXCHANGE / "modules/FormModule.bsl", form_dir / "Form/Module.bsl"),
    ]:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source.read_text().replace("Внешняя обработка КТ_ОбменКарточками.",
                                                    "Обработка расширения КТ_ОбменКарточками."), encoding="utf-8")

    def metadata(kind, name):
        root = ET.Element(tag("MetaDataObject"), {"version": "2.15"})
        node = ET.SubElement(root, tag(kind), {"uuid": uid(kind + "." + name)})
        props = ET.SubElement(node, tag("Properties"))
        text(props, "Name", name)
        synonym(props, "Обмен карточками товаров" if kind != "Role" else "Использование обмена карточками")
        text(props, "Comment", "")
        return root, node, props

    role, _, _ = metadata("Role", ROLE)
    write_xml(OUT / ("Roles/" + ROLE + ".xml"), role)
    rights_ns = "http://v8.1c.ru/8.2/roles"
    def rt(name):
        return "{" + rights_ns + "}" + name
    rights = ET.Element(rt("Rights"), {"{" + NS["xsi"] + "}type": "Rights", "version": "2.15"})
    for name, value in [("setForNewObjects", "false"), ("setForAttributesByDefault", "true"),
                        ("independentRightsOfChildObjects", "false")]:
        ET.SubElement(rights, rt(name)).text = value
    for target, names in [
        ("Configuration." + NAME, ["MainWindowModeNormal"]),
        ("Subsystem." + NAME, ["View"]),
        ("CommonCommand." + COMMAND, ["View"]),
        ("DataProcessor." + PROCESSOR, ["Use", "View"]),
    ]:
        obj = ET.SubElement(rights, rt("object"))
        ET.SubElement(obj, rt("name")).text = target
        for name in names:
            right = ET.SubElement(obj, rt("right"))
            ET.SubElement(right, rt("name")).text = name
            ET.SubElement(right, rt("value")).text = "true"
    ET.register_namespace("", rights_ns)
    write_xml(OUT / ("Roles/" + ROLE + "/Ext/Rights.xml"), rights)
    ET.register_namespace("", NS["m"])

    subsystem, node, props = metadata("Subsystem", NAME)
    synonym(props, "Карточки товаров")
    for name, value in [("IncludeHelpInContents", "false"), ("IncludeInCommandInterface", "true"),
                        ("UseOneCommand", "false"), ("Explanation", None)]:
        text(props, name, value)
    content = ET.SubElement(props, tag("Content"))
    for target in ["CommonCommand." + COMMAND, "DataProcessor." + PROCESSOR]:
        ET.SubElement(content, "{" + NS["xr"] + "}Item",
                      {"{" + NS["xsi"] + "}type": "xr:MDObjectRef"}).text = target
    ET.SubElement(node, tag("ChildObjects"))
    write_xml(OUT / ("Subsystems/" + NAME + ".xml"), subsystem)
    interface_dir = OUT / ("Subsystems/" + NAME + "/Ext")
    interface_dir.mkdir(parents=True, exist_ok=True)
    (interface_dir / "CommandInterface.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<CommandInterface xmlns="http://v8.1c.ru/8.3/xcf/extrnprops" '
        'xmlns:xr="' + NS["xr"] + '" version="2.15">'
        '<CommandsVisibility><Command name="CommonCommand.' + COMMAND + '">'
        '<Visibility><xr:Common>true</xr:Common></Visibility></Command></CommandsVisibility>'
        '</CommandInterface>\n', encoding="utf-8")

    command, _, props = metadata("CommonCommand", COMMAND)
    for name, value in [("Group", "NavigationPanelOrdinary"), ("Representation", "PictureAndText"),
                        ("ToolTip", None), ("Shortcut", None), ("IncludeHelpInContents", "false"),
                        ("CommandParameterType", None), ("ParameterUseMode", "Single"),
                        ("ModifiesData", "false"), ("OnMainServerUnavalableBehavior", "Auto")]:
        text(props, name, value)
    write_xml(OUT / ("CommonCommands/" + COMMAND + ".xml"), command)
    command_dir = OUT / ("CommonCommands/" + COMMAND + "/Ext")
    command_dir.mkdir(parents=True, exist_ok=True)
    (command_dir / "CommandModule.bsl").write_text(
        '&НаКлиенте\nПроцедура ОбработкаКоманды(ПараметрКоманды, ПараметрыВыполненияКоманды)\n'
        '    ОткрытьФорму("Обработка.' + PROCESSOR + '.Форма.Форма");\nКонецПроцедуры\n', encoding="utf-8")

    # Every property follows existing 2.15 exports. The actual platform remains
    # the authority for schema, syntax and applicability checks.
    for path in OUT.rglob("*.xml"):
        ET.parse(path)
    print("Подготовлены исходники расширения 0.1.1; CFE не собирался:", OUT)

if __name__ == "__main__":
    main()
