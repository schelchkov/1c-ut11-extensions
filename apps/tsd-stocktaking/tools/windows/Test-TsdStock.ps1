#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Cluster,
    [Parameter(Mandatory)][string]$TestBase,
    [Parameter(Mandatory)][string]$WarehouseName,
    [Parameter(Mandatory)][string]$Barcode,
    [string]$UserName
)

$ErrorActionPreference = 'Stop'
# В отдельном процессе powershell.exe COM-сеанс освобождается при выходе.
function Quote-ConnectionValue([string]$value) {
    return '"' + $value.Replace('"', '""') + '"'
}

$clsid = [Microsoft.Win32.Registry]::GetValue('HKEY_CLASSES_ROOT\V83.COMConnector\CLSID', '', $null)
if (-not $clsid) {
    throw 'В этой разрядности Windows PowerShell не зарегистрирован V83.COMConnector. Проверьте установку компонента COM-соединение платформы 8.3.22.1750.'
}
$dll = [Microsoft.Win32.Registry]::GetValue("HKEY_CLASSES_ROOT\CLSID\$clsid\InprocServer32", '', $null)
if (-not $dll) { throw 'Не найден путь зарегистрированного COMConnector.' }
$info = (Get-Item -LiteralPath ([Environment]::ExpandEnvironmentVariables($dll).Trim('"'))).VersionInfo
$version = '{0}.{1}.{2}.{3}' -f $info.FileMajorPart,$info.FileMinorPart,$info.FileBuildPart,$info.FilePrivatePart
if ($version -ne '8.3.22.1750') { throw "Версия COMConnector $version. Для этой проверки требуется 8.3.22.1750." }

$connector = New-Object -ComObject V83.COMConnector
$connectionString = 'Srvr=' + (Quote-ConnectionValue $Cluster) + ';Ref=' + (Quote-ConnectionValue $TestBase) + ';'
if ($UserName) {
    $secret = Read-Host "Пароль 1С для $UserName" -AsSecureString
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try {
        $connectionString += 'Usr=' + (Quote-ConnectionValue $UserName) + ';Pwd=' + (Quote-ConnectionValue ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer))) + ';'
    } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}
Write-Host 'Подключение к тестовой базе...'
try {
    $session = $connector.Connect($connectionString)
} catch {
    $message = $_.Exception.GetBaseException().Message
    if ($UserName) {
        $plain = [System.Net.NetworkCredential]::new('', $secret).Password
        if ($plain) { $message = $message.Replace($connectionString, '[строка подключения]').Replace($plain.Replace('"','""'), '***').Replace($plain, '***') }
        $plain = $null
    }
    throw "Внешнее соединение не открыто. $message"
} finally {
    $connectionString = $null
    if ($UserName) { $secret.Dispose() }
}
Write-Host 'Соединение открыто. Чтение склада и штрихкода...'
$warehouseQuery = $session.NewObject('Query')
$warehouseQuery.Text = @'
ВЫБРАТЬ С.Ссылка КАК Склад, С.Наименование КАК Имя
ИЗ Справочник.Склады КАК С
ГДЕ С.Наименование = &Имя И НЕ С.ЭтоГруппа И НЕ С.ПометкаУдаления
'@
$warehouseQuery.SetParameter('Имя', $WarehouseName)
$warehouses = $warehouseQuery.Execute().Select()
if (-not $warehouses.Next()) { throw "Склад с названием $WarehouseName не найден." }
$warehouse = $warehouses.Get(0)
$warehouseName = $warehouses.Get(1)
if ($warehouses.Next()) { throw 'Найдено несколько складов с таким названием. В программе обмена выберите нужную запись из списка.' }

$itemQuery = $session.NewObject('Query')
$itemQuery.Text = @'
ВЫБРАТЬ Ш.Номенклатура, Ш.Характеристика, Ш.Номенклатура.Наименование КАК ИмяТовара,
    ПРЕДСТАВЛЕНИЕ(Ш.Характеристика) КАК ВидХарактеристики, ПРЕДСТАВЛЕНИЕ(Ш.Номенклатура.ЕдиницаИзмерения) КАК Единица
ИЗ РегистрСведений.ШтрихкодыНоменклатуры КАК Ш
ГДЕ Ш.Штрихкод = &Код
'@
$itemQuery.SetParameter('Код', $Barcode)
$item = $itemQuery.Execute().Select()
if (-not $item.Next()) { throw "Штрихкод $Barcode отсутствует в базе." }

$query = $session.NewObject('Query')
$query.Text = @'
ВЫБРАТЬ ЕСТЬNULL(СУММА(О.ВНаличииОстаток), 0) КАК Количество
ИЗ РегистрНакопления.ТоварыНаСкладах.Остатки(,
    Склад = &Склад И Номенклатура = &Товар И Характеристика = &Характеристика) КАК О
'@
$query.SetParameter('Склад', $warehouse)
$query.SetParameter('Товар', $item.Get(0))
$query.SetParameter('Характеристика', $item.Get(1))
$result = $query.Execute().Select()
$balance = 0
if ($result.Next()) { $balance = $result.Get(0) }
[pscustomobject]@{
    'Склад' = $warehouseName
    'Товар' = $item.Get(2)
    'Характеристика' = $item.Get(3)
    'Штрихкод' = $Barcode
    'В наличии по складу' = $balance
    'Единица учета' = $item.Get(4)
}
