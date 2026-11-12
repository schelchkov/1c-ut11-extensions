#!/usr/bin/env python3
"""Audit a Designer export of quick printing; never runs 1C or decodes the CFE."""

import argparse
import hashlib
import json
from pathlib import Path
import sys
import unicodedata
import xml.etree.ElementTree as ET

from audit_article_analogs_extension import orphan_event_bindings
from check_quick_label_printing_reference import check_blocks, require


NS = {"m": "http://v8.1c.ru/8.3/MDClasses"}
MODULES = {
    "modules/БПЦ_БыстраяПечатьКлиент.bsl": "CommonModules/БПЦ_БыстраяПечатьКлиент/Ext/Module.bsl",
    "modules/БПЦ_БыстраяПечатьВызовСервера.bsl": "CommonModules/БПЦ_БыстраяПечатьВызовСервера/Ext/Module.bsl",
    "forms/ЧекККМ.ФормаДокументаРМК.bsl": "Documents/ЧекККМ/Forms/ФормаДокументаРМК/Ext/Form/Module.bsl",
    "forms/ПодборТоваровВДокументПродажи.Форма.bsl": "DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/Form/Module.bsl",
    "forms/ПечатьЭтикетокИЦенников.ФормаТовары.bsl": "DataProcessors/ПечатьЭтикетокИЦенников/Forms/ФормаТовары/Ext/Form/Module.bsl",
}


def audit(directory, reference, candidate, cfe):
    files = sorted(p for p in directory.rglob("*") if p.is_file())
    require(files, "No exported files")
    metadata = {}
    xml_count = 0
    borrowed = 0
    own = []
    for path in files:
        if path.suffix != ".xml":
            continue
        root = ET.parse(path).getroot()
        xml_count += 1
        if root.tag != "{" + NS["m"] + "}MetaDataObject":
            continue
        obj = list(root)[0]
        props = obj.find("m:Properties", NS)
        relative = unicodedata.normalize("NFC", str(path.relative_to(directory)))
        metadata[relative] = obj
        base_uuid = props.findtext("m:ExtendedConfigurationObject", namespaces=NS)
        if base_uuid:
            base = list(ET.parse(reference / relative).getroot())[0]
            require(base_uuid == base.get("uuid"), "Borrowed UUID differs: " + relative)
            require(props.findtext("m:ObjectBelonging", namespaces=NS) == "Adopted", "Borrowed object has another belonging: " + relative)
            borrowed += 1
        else:
            kind = obj.tag.split("}")[-1]
            name = props.findtext("m:Name", namespaces=NS)
            require(kind in {"Configuration", "CommonModule", "Role"}, "Unexpected new object: " + relative)
            require(name.startswith("БПЦ_"), "Unexpected new object prefix: " + name)
            own.append(kind + "." + name)

    config = metadata["Configuration.xml"]
    props = config.find("m:Properties", NS)
    expected = {"Name": "БПЦ_БыстраяПечать", "Version": "0.1.0", "NamePrefix": "БПЦ_",
                "ConfigurationExtensionPurpose": "Customization",
                "ConfigurationExtensionCompatibilityMode": "Version8_3_17"}
    for key, value in expected.items():
        require(props.findtext("m:" + key, namespaces=NS) == value, "Unexpected extension property: " + key)

    client = {"Global": "false", "ClientManagedApplication": "true", "Server": "false",
              "ExternalConnection": "false", "ClientOrdinaryApplication": "false",
              "ServerCall": "false", "Privileged": "false", "ReturnValuesReuse": "DontUse"}
    server = dict(client, ClientManagedApplication="false", Server="true", ServerCall="true")
    for name, values in [("БПЦ_БыстраяПечатьКлиент", client), ("БПЦ_БыстраяПечатьВызовСервера", server)]:
        module_props = metadata["CommonModules/" + name + ".xml"].find("m:Properties", NS)
        for key, value in values.items():
            require(module_props.findtext("m:" + key, namespaces=NS) == value, f"Wrong module setting: {name}.{key}")

    require(len(list(directory.rglob("*.bsl"))) == len(MODULES), "Unexpected module count")
    comparisons = []
    forms = 0
    for original, relative in MODULES.items():
        source = (directory / relative).read_text(encoding="utf-8-sig")
        check_blocks(source, relative)
        before = (candidate / original).read_text(encoding="utf-8-sig")
        # Allow only the observed indentation of the first comment, plus BOM/EOL.
        old_lines, new_lines = before.splitlines(), source.splitlines()
        require(old_lines[0].startswith("//") and new_lines[0].lstrip() == old_lines[0], "First comment changed: " + relative)
        require(old_lines[1:] == new_lines[1:], "Code differs from candidate: " + relative)
        comparisons.append({"path": relative, "result": "same code; first-comment indentation and BOM/EOL ignored"})
        if relative.startswith("CommonModules/"):
            continue
        form_xml = directory / relative.replace("Form/Module.bsl", "Form.xml")
        missing = orphan_event_bindings(form_xml.read_text(encoding="utf-8-sig"), source)
        require(not missing, "Orphan form events: " + str(missing))
        forms += 1

    binary = cfe.read_bytes()
    require(len(binary) > 16 and binary[:4] == bytes.fromhex("ffffff7f"), "Unexpected binary file header")
    return {
        "extension": expected["Name"], "version": expected["Version"], "uuid": config.get("uuid"),
        "files": len(files), "xml_files_parsed": xml_count, "bsl_modules": len(MODULES),
        "borrowed_uuid_mappings": borrowed, "own_root_objects": sorted(own),
        "forms_checked_for_orphan_events": forms, "orphan_event_bindings": [],
        "module_properties": "passed", "candidate_comparison": comparisons,
        "cfe": {"size_bytes": len(binary), "sha256": hashlib.sha256(binary).hexdigest(),
                "content_decoded": False},
        "scope": "Static export audit only; platform syntax/applicability/runtime were not run by the agent. CFE-to-export correspondence relies on the user's export, not independent binary decoding."
    }


if __name__ == "__main__":
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", type=Path, default=project / "src/quick-label-printing/designer")
    parser.add_argument("--reference", type=Path, default=project / "reference/ut-11.5.12.64/Configuration_reference")
    parser.add_argument("--candidate", type=Path, default=project / "src/quick-label-printing")
    parser.add_argument("--cfe", type=Path, default=project / "dist/БПЦ_БыстраяПечать_0.1.0.cfe")
    args = parser.parse_args()
    try:
        print(json.dumps(audit(args.directory, args.reference, args.candidate, args.cfe), ensure_ascii=False, indent=2))
    except (ValueError, OSError, ET.ParseError, KeyError, IndexError, AttributeError) as error:
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
