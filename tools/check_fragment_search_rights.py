#!/usr/bin/env python3
"""Validate explicit fragment-search role permissions, without executing 1C."""

from pathlib import Path
import hashlib
import xml.etree.ElementTree as ET


RIGHTS_PATH = "Roles/ПФ_ОсновнаяРоль/Ext/Rights.xml"
REGISTER = "InformationRegister.ПФ_НастройкиРабочихМест"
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
    if len(objects) != 1 or objects[0].findtext("r:name", namespaces=NS) != REGISTER:
        raise ValueError("Role must grant access only to the extension settings register")
    rights = objects[0].findall("r:right", NS)
    grants = {e.findtext("r:name", namespaces=NS): e.findtext("r:value", namespaces=NS) for e in rights}
    if len(rights) != 2 or grants != {"Read": "true", "Update": "true"}:
        raise ValueError("Settings register requires exactly Read and Update")
    if any(len(e) != 2 for e in rights):
        raise ValueError("Unexpected field or record restrictions in settings role")
    if len(root) != 4 or len(objects[0]) != 3:
        raise ValueError("Unexpected additional role settings")
    return {"role": "ПФ_ОсновнаяРоль", "object": REGISTER, "permissions": ["Read", "Update"],
            "set_for_new_objects": False, "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            "scope": "Static explicit-rights policy only; actual user assignment and 1C runtime not verified"}
