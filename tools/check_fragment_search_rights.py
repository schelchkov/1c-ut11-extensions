#!/usr/bin/env python3
"""Validate explicit fragment-search role permissions, without executing 1C."""

from pathlib import Path
import hashlib
import xml.etree.ElementTree as ET


RIGHTS_PATH = "Roles/ПФ_ОсновнаяРоль/Ext/Rights.xml"
REGISTER = "InformationRegister.ПФ_НастройкиРабочихМест"
CONFIGURATION = "Configuration.ПФ_ПоискПоФрагментам"
CONFIGURATION_RIGHTS = {"MainWindowModeNormal", "MainWindowModeWorkplace", "MainWindowModeEmbeddedWorkplace",
                        "MainWindowModeFullscreenWorkplace", "MainWindowModeKiosk", "AnalyticsSystemClient"}
NS = {"r": "http://v8.1c.ru/8.2/roles"}


def validate_settings_rights(directory):
    path = Path(directory) / RIGHTS_PATH
    if not path.is_file():
        raise ValueError("Missing explicit settings-register rights: " + RIGHTS_PATH)
    root = ET.parse(path).getroot()
    if root.tag != "{" + NS["r"] + "}Rights" or root.get("version") != "2.15":
        raise ValueError("Unexpected role rights format")
    for name, expected in {"setForNewObjects": "false", "setForAttributesByDefault": "true",
                           "independentRightsOfChildObjects": "false"}.items():
        if root.findtext("r:" + name, namespaces=NS) != expected:
            raise ValueError("Unsafe or incomplete role flag: " + name)
    objects = root.findall("r:object", NS)
    by_name = {obj.findtext("r:name", namespaces=NS): obj for obj in objects}
    if len(by_name) != len(objects) or set(by_name) not in ({REGISTER}, {REGISTER, CONFIGURATION}):
        raise ValueError("Role data access must be limited only to the extension settings register")
    register_object = by_name[REGISTER]
    rights = register_object.findall("r:right", NS)
    grants = {e.findtext("r:name", namespaces=NS): e.findtext("r:value", namespaces=NS) for e in rights}
    if len(rights) != 2 or grants != {"Read": "true", "Update": "true"}:
        raise ValueError("Settings register requires exactly Read and Update")
    if any(len(e) != 2 for e in rights):
        raise ValueError("Unexpected field or record restrictions in settings role")
    if len(root) != 3 + len(objects) or len(register_object) != 3:
        raise ValueError("Unexpected additional role settings")
    configuration_permissions = {}
    if CONFIGURATION in by_name:
        config = by_name[CONFIGURATION]
        config_rights = config.findall("r:right", NS)
        configuration_permissions = {e.findtext("r:name", namespaces=NS): e.findtext("r:value", namespaces=NS)
                                     for e in config_rights}
        if (len(config) != 7 or len(config_rights) != 6
                or configuration_permissions != {name: "true" for name in CONFIGURATION_RIGHTS}
                or any(len(e) != 2 for e in config_rights)):
            raise ValueError("Unexpected configuration permission; only the verified six client/window modes are allowed")
    return {"role": "ПФ_ОсновнаяРоль", "object": REGISTER, "permissions": ["Read", "Update"],
            "configuration_permissions": configuration_permissions,
            "set_for_new_objects": False, "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            "scope": "Static explicit-rights policy only; actual user assignment and 1C runtime not verified"}
