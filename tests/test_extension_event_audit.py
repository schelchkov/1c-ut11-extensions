import importlib.util
from pathlib import Path
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "tools/audit_article_analogs_extension.py"
SPEC = importlib.util.spec_from_file_location("extension_audit", SCRIPT)
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


class EventBindingTests(unittest.TestCase):
    def test_generated_handler_replaced_by_annotated_method_is_orphaned(self):
        xml = '<Form xmlns="http://v8.1c.ru/8.3/xcf/logform"><Events><Event name="OnCreateAtServer" callType="After">ПА_ПриСозданииНаСервереПосле</Event></Events></Form>'
        bsl = '&После("ПриСозданииНаСервере")\nПроцедура ПА_ПослеСозданияНаСервере(Отказ, СтандартнаяОбработка)\nКонецПроцедуры'
        self.assertEqual(AUDIT.orphan_event_bindings(xml, bsl)[0]["handler"], "ПА_ПриСозданииНаСервереПосле")

    def test_existing_handler_is_matched_case_insensitively(self):
        xml = '<Form xmlns="http://v8.1c.ru/8.3/xcf/logform"><Events><Event name="OnCreateAtServer" callType="After">ПА_ПОСЛЕ</Event></Events></Form>'
        self.assertEqual(AUDIT.orphan_event_bindings(xml, 'Процедура ПА_После(Отказ)\nКонецПроцедуры'), [])

    def test_inherited_event_does_not_require_extension_implementation(self):
        xml = '<Form xmlns="http://v8.1c.ru/8.3/xcf/logform"><BaseForm><Events><Event name="OnOpen">ПриОткрытии</Event></Events></BaseForm></Form>'
        self.assertEqual(AUDIT.orphan_event_bindings(xml, ''), [])


if __name__ == "__main__":
    unittest.main()
