param(
    [Parameter(Mandatory=$true)][string]$DesignerPath,
    [Parameter(Mandatory=$true)][string]$TestBaseName,
    [string]$OutputPath = (Join-Path $PSScriptRoot 'КТ_ОбменКарточками_0.1.0-dev.epf')
)
$ErrorActionPreference = 'Stop'
$rootXml = Join-Path $PSScriptRoot 'designer\КТ_ОбменКарточками.xml'
$logPath = "$OutputPath.build.log"
if (!(Test-Path $DesignerPath)) { throw 'Не найден 1cv8.exe Конфигуратора.' }
if (!(Test-Path $rootXml)) { throw 'Не найдены подготовленные исходники XML.' }
if (Test-Path $OutputPath) { throw 'Выходной файл уже существует. Укажите новое имя, чтобы не принять старую EPF за результат сборки.' }
# Use a saved connection to a TEST infobase. Passwords are not stored in this script.
& $DesignerPath DESIGNER /IBName $TestBaseName /LoadExternalDataProcessorOrReportFromFiles $rootXml $OutputPath /Out $logPath
if ($LASTEXITCODE -ne 0 -or !(Test-Path $OutputPath)) { throw "Сборка не подтверждена. Проверьте $logPath" }
Write-Host "Получен файл: $OutputPath"
Write-Host 'Откройте его в Конфигураторе и выполните синтаксический контроль перед запуском в тестовой базе.'
