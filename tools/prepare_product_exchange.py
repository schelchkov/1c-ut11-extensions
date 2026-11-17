#!/usr/bin/env python3
"""Prepare an external processor XML candidate. This does not compile an EPF."""
from pathlib import Path
from uuid import UUID, uuid5
import shutil
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src/product-content-exchange"
OUT = SOURCE / "designer"
NAME = "КТ_ОбменКарточками"
NAMESPACE = UUID("86c9b1b6-3c45-4895-a915-4187aba2bfde")

def uid(name):
    return str(uuid5(NAMESPACE, name))

NS = 'xmlns="http://v8.1c.ru/8.3/MDClasses" xmlns:app="http://v8.1c.ru/8.2/managed-application/core" xmlns:cfg="http://v8.1c.ru/8.1/data/enterprise/current-config" xmlns:v8="http://v8.1c.ru/8.1/data/core" xmlns:xr="http://v8.1c.ru/8.3/xcf/readable" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
FORM_NS = NS.replace("http://v8.1c.ru/8.3/MDClasses", "http://v8.1c.ru/8.3/xcf/logform", 1)

def title(value):
    return f"<v8:item><v8:lang>ru</v8:lang><v8:content>{value}</v8:content></v8:item>"

def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    ET.fromstring(value)
    path.write_text(value, encoding="utf-8")

def main():
    write(OUT / f"{NAME}.xml", f'''<?xml version="1.0" encoding="UTF-8"?>
<MetaDataObject {NS} version="2.15">
<ExternalDataProcessor uuid="{uid("processor")}">
<InternalInfo><xr:ContainedObject><xr:ClassId>c3831ec8-d8d5-4f93-8a22-f9bfae07327f</xr:ClassId><xr:ObjectId>{uid("contained")}</xr:ObjectId></xr:ContainedObject>
<xr:GeneratedType name="ExternalDataProcessorObject.{NAME}" category="Object"><xr:TypeId>{uid("type")}</xr:TypeId><xr:ValueId>{uid("value")}</xr:ValueId></xr:GeneratedType></InternalInfo>
<Properties><Name>{NAME}</Name><Synonym>{title("Обмен карточками товаров")}</Synonym><Comment>Кандидат 0.1.0-dev. Только для тестовой базы до проверки.</Comment><DefaultForm>ExternalDataProcessor.{NAME}.Form.Форма</DefaultForm><AuxiliaryForm/></Properties>
<ChildObjects><Form>Форма</Form></ChildObjects></ExternalDataProcessor></MetaDataObject>''')
    write(OUT / NAME / "Forms/Форма.xml", f'''<?xml version="1.0" encoding="UTF-8"?>
<MetaDataObject {NS} version="2.15"><Form uuid="{uid("form")}"><Properties>
<Name>Форма</Name><Synonym>{title("Обмен карточками товаров")}</Synonym><Comment/><FormType>Managed</FormType><IncludeHelpInContents>false</IncludeHelpInContents>
<UsePurposes><v8:Value xsi:type="app:ApplicationUsePurpose">PlatformApplication</v8:Value></UsePurposes><ExtendedPresentation/>
</Properties></Form></MetaDataObject>''')
    commands = [("Выгрузить", "Выгрузить каталог"), ("ВыбратьПакет", "Выбрать пакет"),
                ("Проверить", "Проверить"), ("Записать", "Записать"),
                ("Восстановить", "Вернуть изменения"), ("СохранитьРезультат", "Сохранить результат")]
    buttons = "".join(f'<Button name="Кнопка{name}" id="{10+i}"><Type>CommandBarButton</Type><CommandName>Form.Command.{name}</CommandName></Button>' for i, (name, label) in enumerate(commands))
    actions = "".join(f'<Command name="{name}" id="{i+1}"><Title>{title(label)}</Title><Action>КТ_{name}</Action></Command>' for i, (name, label) in enumerate(commands))
    attributes = "".join(f'<Attribute name="{name}" id="{i+2}"><Type><v8:Type>xs:string</v8:Type><v8:StringQualifiers><v8:Length>0</v8:Length><v8:AllowedLength>Variable</v8:AllowedLength></v8:StringQualifiers></Type></Attribute>' for i, name in enumerate(["ТекстПакета", "РезультатJSON", "Журнал"]))
    write(OUT / NAME / "Forms/Форма/Ext/Form.xml", f'''<?xml version="1.0" encoding="UTF-8"?>
<Form {FORM_NS} version="2.15">
<AutoCommandBar name="ФормаКоманднаяПанель" id="-1"><Autofill>false</Autofill><ChildItems>{buttons}</ChildItems></AutoCommandBar>
<ChildItems><InputField name="Журнал" id="30"><DataPath>Журнал</DataPath><MultiLine>true</MultiLine><ReadOnly>true</ReadOnly><Width>110</Width><Height>24</Height><VerticalStretch>true</VerticalStretch></InputField></ChildItems>
<Attributes><Attribute name="Объект" id="1"><Type><v8:Type>cfg:ExternalDataProcessorObject.{NAME}</v8:Type></Type><MainAttribute>true</MainAttribute></Attribute>{attributes}</Attributes>
<Commands>{actions}</Commands></Form>''')
    destinations = [
        (SOURCE / "modules/ObjectModule.bsl", OUT / NAME / "Ext/ObjectModule.bsl"),
        (SOURCE / "modules/FormModule.bsl", OUT / NAME / "Forms/Форма/Ext/Form/Module.bsl"),
    ]
    for src, dst in destinations:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
    print("Подготовлены XML и модули. EPF не собиралась:", OUT / f"{NAME}.xml")

if __name__ == "__main__":
    main()
