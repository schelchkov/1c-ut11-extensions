#!/usr/bin/env python3
"""Audit the received fragment-search export; does NOT run 1C or decode CFE."""

import argparse
import hashlib
import json
from pathlib import Path
import sys
import unicodedata
import xml.etree.ElementTree as ET

from audit_article_analogs_extension import orphan_event_bindings
from check_quick_label_printing_reference import check_blocks, require
from check_fragment_search_rights import validate_settings_rights


NS = {"m": "http://v8.1c.ru/8.3/MDClasses", "v": "http://v8.1c.ru/8.1/data/core",
      "xr": "http://v8.1c.ru/8.3/xcf/readable"}
MODULES = {
    "forms/ПодборТоваровВДокументПродажи.Форма.bsl": "DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/Form/Module.bsl",
    "modules/ПодборТоваровСервер.bsl": "CommonModules/ПодборТоваровСервер/Ext/Module.bsl",
    "modules/ПФ_НастройкиРабочегоМестаСервер.bsl": "CommonModules/ПФ_НастройкиРабочегоМестаСервер/Ext/Module.bsl",
}


def inventory(directory):
    result = {}
    for path in directory.rglob("*"):
        if not path.is_file() or path.name == ".DS_Store":
            continue
        relative = unicodedata.normalize("NFC", path.relative_to(directory).as_posix())
        require(relative not in result, "Duplicate normalized path: " + relative)
        result[relative] = path
    return result


def audit(directory, reference, candidate, original, cfe, expected_version="0.1.0"):
    files = inventory(directory)
    received = inventory(original)
    require(files and files.keys() == received.keys(), "Saved export file list differs from original")
    for relative, path in files.items():
        # Git normalizes CRLF to LF for XML and BSL, keeping the original snapshot separate.
        require(path.read_bytes().replace(b"\r\n", b"\n") == received[relative].read_bytes().replace(b"\r\n", b"\n"),
                "Export content differs from original: " + relative)
    xml_count, borrowed = 0, 0
    metadata, own = {}, []
    for relative, path in files.items():
        if path.suffix != ".xml":
            continue
        root = ET.parse(path).getroot()
        xml_count += 1
        if root.tag != "{" + NS["m"] + "}MetaDataObject":
            continue
        obj = list(root)[0]
        props = obj.find("m:Properties", NS)
        metadata[relative] = obj
        base_uuid = props.findtext("m:ExtendedConfigurationObject", namespaces=NS)
        if base_uuid:
            base = list(ET.parse(reference / relative).getroot())[0]
            require(base_uuid == base.get("uuid"), "Wrong borrowed UUID: " + relative)
            require(props.findtext("m:ObjectBelonging", namespaces=NS) == "Adopted", "Wrong belonging: " + relative)
            borrowed += 1
        else:
            name = props.findtext("m:Name", namespaces=NS)
            require(name.startswith("ПФ_"), "Unexpected own name: " + name)
            own.append(obj.tag.split("}")[-1] + "." + name)

    require(set(own) == {"Configuration.ПФ_ПоискПоФрагментам", "CommonModule.ПФ_НастройкиРабочегоМестаСервер",
                         "InformationRegister.ПФ_НастройкиРабочихМест", "Role.ПФ_ОсновнаяРоль"}, "Unexpected own objects")
    props = metadata["Configuration.xml"].find("m:Properties", NS)
    for key, value in {"Name": "ПФ_ПоискПоФрагментам", "Version": expected_version, "NamePrefix": "ПФ_",
                       "ConfigurationExtensionPurpose": "Customization",
                       "ConfigurationExtensionCompatibilityMode": "Version8_3_17"}.items():
        require(props.findtext("m:" + key, namespaces=NS) == value, "Wrong extension property: " + key)
    roles = [e.text for e in props.findall("m:DefaultRoles/xr:Item", NS)]
    require(roles == ["Role.ПФ_ОсновнаяРоль"], "Unexpected default roles")

    module_props = metadata["CommonModules/ПФ_НастройкиРабочегоМестаСервер.xml"].find("m:Properties", NS)
    for key, value in {"Global": "false", "ClientManagedApplication": "false", "Server": "true",
                       "ExternalConnection": "false", "ClientOrdinaryApplication": "false",
                       "ServerCall": "false", "Privileged": "false", "ReturnValuesReuse": "DontUse"}.items():
        require(module_props.findtext("m:" + key, namespaces=NS) == value, "Wrong settings module property: " + key)

    register = metadata["InformationRegisters/ПФ_НастройкиРабочихМест.xml"]
    reg_props = register.find("m:Properties", NS)
    require(reg_props.findtext("m:InformationRegisterPeriodicity", namespaces=NS) == "Nonperiodical", "Wrong periodicity")
    require(reg_props.findtext("m:WriteMode", namespaces=NS) == "Independent", "Wrong write mode")
    children = register.find("m:ChildObjects", NS)
    require(len(children) == 2, "Unexpected register fields")
    dimension = children.find("m:Dimension/m:Properties", NS)
    resource = children.find("m:Resource/m:Properties", NS)
    require(dimension.findtext("m:Name", namespaces=NS) == "РабочееМесто", "Wrong dimension")
    require(dimension.findtext("m:Type/v:Type", namespaces=NS) == "cfg:CatalogRef.РабочиеМеста", "Wrong dimension type")
    require(resource.findtext("m:Name", namespaces=NS) == "ПоискПоФрагментам", "Wrong resource")
    require(resource.findtext("m:Type/v:Type", namespaces=NS) == "xs:boolean", "Wrong resource type")

    require(sum(p.suffix == ".bsl" for p in files.values()) == len(MODULES), "Unexpected BSL count")
    comparisons = []
    for source_name, relative in MODULES.items():
        source = files[relative].read_text(encoding="utf-8-sig")
        check_blocks(source, relative)
        old = (candidate / source_name).read_text(encoding="utf-8-sig").splitlines()
        new = source.splitlines()
        require(old[0].lstrip() == new[0].lstrip() and old[1:] == new[1:], "Code changed: " + relative)
        require("УстановитьПривилегированныйРежим" not in source, "Own code elevates privileges")
        comparisons.append({"path": relative, "result": "same code; first-comment indentation and BOM/EOL ignored"})
    form_relative = MODULES["forms/ПодборТоваровВДокументПродажи.Форма.bsl"]
    missing = orphan_event_bindings(files[form_relative.replace("Form/Module.bsl", "Form.xml")].read_text(encoding="utf-8-sig"),
                                    files[form_relative].read_text(encoding="utf-8-sig"))
    require(not missing, "Orphan event bindings: " + str(missing))
    binary = cfe.read_bytes()
    require(len(binary) > 16 and binary[:4] == bytes.fromhex("ffffff7f"), "Unexpected CFE container header")
    rights = sorted(k for k in files if k.endswith("/Rights.xml"))
    rights_policy = validate_settings_rights(directory) if expected_version == "0.1.2" else None
    return {"extension": "ПФ_ПоискПоФрагментам", "version": expected_version,
            "uuid": metadata["Configuration.xml"].get("uuid"), "files": len(files),
            "xml_files_parsed": xml_count, "bsl_modules": len(MODULES), "borrowed_uuid_mappings": borrowed,
            "own_root_objects": sorted(own), "module_properties": "passed", "register_structure": "passed",
            "forms_checked_for_orphan_events": 1, "orphan_event_bindings": [], "candidate_comparison": comparisons,
            "default_roles": roles, "role_rights_files": rights,
            "explicit_settings_rights": rights_policy,
            "role_rights_scope": "Static role metadata and explicit rights where present; actual user assignment and effective permissions need runtime verification.",
            "original_snapshot_comparison": "same file set and contents; Git CRLF-to-LF normalization permitted",
            "cfe": {"size_bytes": len(binary), "sha256": hashlib.sha256(binary).hexdigest(), "content_decoded": False},
            "scope": "Static export audit only; platform syntax/applicability/runtime and performance were not run by the agent. CFE-to-export correspondence relies on the user's matching exports, not independent binary decoding."}


if __name__ == "__main__":
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", choices=("0.1.0", "0.1.1", "0.1.2"), default="0.1.0")
    parser.add_argument("--directory", type=Path, default=project / "src/fragment-search/designer")
    parser.add_argument("--reference", type=Path, default=project / "reference/ut-11.5.12.64/Configuration_reference")
    parser.add_argument("--candidate", type=Path, default=project / "src/fragment-search")
    parser.add_argument("--original", type=Path)
    parser.add_argument("--cfe", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    try:
        original = args.original or project / "reference/fragment-search" / args.version / "designer"
        cfe = args.cfe or project / "dist" / ("ПФ_ПоискПоФрагментам_" + args.version + ".cfe")
        report = json.dumps(audit(args.directory, args.reference, args.candidate, original, cfe, args.version), ensure_ascii=False, indent=2) + "\n"
        if args.report:
            args.report.write_text(report, encoding="utf-8")
        print(report, end="")
    except (ValueError, OSError, ET.ParseError, KeyError, AttributeError, IndexError) as error:
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
