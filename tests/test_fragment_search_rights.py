"""Regression and scope checks for the missing cashier permissions."""

from pathlib import Path
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "tools"))
from check_fragment_search_rights import CONFIGURATION, CONFIGURATION_RIGHTS, NS, REGISTER, RIGHTS_PATH, validate_settings_rights


class SettingsRightsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.path = self.directory / RIGHTS_PATH
        self.path.parent.mkdir(parents=True)
        self.root = ET.parse(PROJECT / "src/fragment-search/designer" / RIGHTS_PATH).getroot()

    def save(self):
        ET.ElementTree(self.root).write(self.path, encoding="utf-8", xml_declaration=True)

    def settings_object(self):
        return next(e for e in self.root.findall("r:object", NS) if e.findtext("r:name", namespaces=NS) == REGISTER)

    def test_actual_candidate_grants_only_settings_read_write(self):
        result = validate_settings_rights(PROJECT / "src/fragment-search/designer")
        self.assertEqual(result["permissions"], ["Read", "Update"])
        self.assertFalse(result["set_for_new_objects"])

    def test_missing_rights_reproduces_previous_package_defect(self):
        with self.assertRaisesRegex(ValueError, "Missing explicit"):
            validate_settings_rights(self.directory)

    def test_missing_read_or_update_is_rejected(self):
        for name in ["Read", "Update"]:
            with self.subTest(name=name):
                self.root = ET.parse(PROJECT / "src/fragment-search/designer" / RIGHTS_PATH).getroot()
                obj = self.settings_object()
                item = next(e for e in obj.findall("r:right", NS) if e.findtext("r:name", namespaces=NS) == name)
                obj.remove(item)
                self.save()
                with self.assertRaisesRegex(ValueError, "exactly Read and Update"):
                    validate_settings_rights(self.directory)

    def test_borrowed_catalog_access_is_rejected(self):
        self.settings_object().find("r:name", NS).text = "Catalog.Номенклатура"
        self.save()
        with self.assertRaisesRegex(ValueError, "only to the extension settings"):
            validate_settings_rights(self.directory)

    def test_access_to_future_objects_is_rejected(self):
        self.root.find("r:setForNewObjects", NS).text = "true"
        self.save()
        with self.assertRaisesRegex(ValueError, "setForNewObjects"):
            validate_settings_rights(self.directory)

    def test_additional_permissions_are_rejected(self):
        obj = self.settings_object()
        right = ET.SubElement(obj, "{" + NS["r"] + "}right")
        ET.SubElement(right, "{" + NS["r"] + "}name").text = "Edit"
        ET.SubElement(right, "{" + NS["r"] + "}value").text = "true"
        self.save()
        with self.assertRaisesRegex(ValueError, "exactly Read and Update"):
            validate_settings_rights(self.directory)

    def test_verified_client_window_permissions_are_accepted(self):
        result = validate_settings_rights(PROJECT / "src/fragment-search/designer")
        self.assertEqual(set(result["configuration_permissions"]), CONFIGURATION_RIGHTS)

    def test_administration_permission_is_rejected(self):
        obj = next(e for e in self.root.findall("r:object", NS) if e.findtext("r:name", namespaces=NS) == CONFIGURATION)
        obj.find("r:right/r:name", NS).text = "Administration"
        self.save()
        with self.assertRaisesRegex(ValueError, "Unexpected configuration permission"):
            validate_settings_rights(self.directory)

    def test_original_minimal_role_without_window_permissions_is_accepted(self):
        obj = next(e for e in self.root.findall("r:object", NS) if e.findtext("r:name", namespaces=NS) == CONFIGURATION)
        self.root.remove(obj)
        self.save()
        self.assertEqual(validate_settings_rights(self.directory)["configuration_permissions"], {})


if __name__ == "__main__":
    unittest.main()
