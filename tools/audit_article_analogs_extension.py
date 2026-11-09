#!/usr/bin/env python3
"""Find orphan form-event bindings in an exported 1C extension (no BSL execution)."""

import argparse
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


FORM = Path("DataProcessors/ПодборТоваровВДокументПродажи/Forms/Форма/Ext/Form.xml")
MODULE = FORM.parent / "Form/Module.bsl"
NAMESPACE = {"f": "http://v8.1c.ru/8.3/xcf/logform"}


def orphan_event_bindings(form_xml, module_text):
    """Inspect extension-owned event bindings, excluding the embedded BaseForm."""
    root = ET.fromstring(form_xml)
    methods = set(re.findall(r"^\s*(?:Процедура|Функция)\s+([^\s(]+)\s*\(", module_text, re.MULTILINE | re.IGNORECASE))
    methods = {name.casefold() for name in methods}
    missing = []
    events = root.find("f:Events", NAMESPACE)
    for event in [] if events is None else events:
        handler = (event.text or "").strip()
        if handler and handler.casefold() not in methods:
            missing.append({"event": event.get("name"), "callType": event.get("callType"), "handler": handler})
    return missing


def audit(directory):
    form = (directory / FORM).read_text(encoding="utf-8-sig")
    module = (directory / MODULE).read_text(encoding="utf-8-sig")
    return orphan_event_bindings(form, module)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", type=Path, default=Path(__file__).resolve().parents[1] / "src/article-analogs/designer")
    args = parser.parse_args()
    try:
        missing = audit(args.directory)
    except (OSError, ET.ParseError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
    print(json.dumps({"orphan_event_bindings": missing, "scope": "Static XML-to-BSL binding check; not a platform applicability or runtime test"}, ensure_ascii=False, indent=2))
    sys.exit(1 if missing else 0)
