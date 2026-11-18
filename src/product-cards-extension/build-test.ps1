param(
    [Parameter(Mandatory=$true)][string]$DesignerPath,
    [Parameter(Mandatory=$true)][string]$TestBaseName,
    [string]$OutputPath = (Join-Path $PSScriptRoot 'КТ_КарточкиТоваров_0.1.0.cfe'),
    [string]$UserName = ''
)
$ErrorActionPreference = 'Stop'
$extensionName = 'КТ_КарточкиТоваров'
$sourcePath = Join-Path $PSScriptRoot 'designer'
if (!(Test-Path -LiteralPath $DesignerPath)) { throw 'Не найден Конфигуратор 1cv8.exe.' }
if ((Split-Path $DesignerPath -Leaf) -ne '1cv8.exe') { throw 'Нужен 1cv8.exe, а не тонкий клиент 1cv8c.exe.' }
$version = (Get-Item -LiteralPath $DesignerPath).VersionInfo.FileVersion
if (!$version.StartsWith('8.3.22.1750')) { throw "Нужна платформа 8.3.22.1750, обнаружена $version." }
if (!(Test-Path -LiteralPath (Join-Path $sourcePath 'Configuration.xml'))) { throw 'Нет исходников расширения.' }
if (Test-Path -LiteralPath $OutputPath) { throw 'CFE уже существует. Выберите новое имя через -OutputPath.' }
foreach ($value in @($DesignerPath, $TestBaseName, $OutputPath, $UserName, $sourcePath)) {
    if ($value.Contains('"') -or $value.Contains([string][char]10) -or $value.Contains([string][char]13)) {
        throw 'Недопустимый символ в параметре.'
    }
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)
[System.IO.Directory]::CreateDirectory((Split-Path $OutputPath -Parent)) | Out-Null
$runId = [Guid]::NewGuid().ToString('N')
$baseArgs = @('DESIGNER', '/IBName', $TestBaseName)
if ($UserName) { $baseArgs += @('/N', $UserName) }
# Passwords are entered in the native login dialog and are never saved here.
function Invoke-DesignerStep([string]$Step, [string[]]$Commands) {
    $log = "$OutputPath.$runId.$Step.log"
    $arguments = $baseArgs + $Commands + @('/Out', $log)
    $quoted = ($arguments | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $process = Start-Process -FilePath $DesignerPath -ArgumentList $quoted -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Ошибка этапа $Step. Код $($process.ExitCode). Журнал: $log" }
    Write-Host "Завершен этап $Step. Проверьте журнал: $log"
}
# Never run these commands without -Extension. No /UpdateDBCfg or main load.
Invoke-DesignerStep 'load' @('/LoadConfigFromFiles', $sourcePath, '-Extension', $extensionName)
Invoke-DesignerStep 'check' @('/CheckConfig', '-Extension', $extensionName, '-ThinClient', '-Server',
    '-ConfigLogIntegrity', '-IncorrectReferences', '-HandlersExistence', '-ExtendedModulesCheck')
Invoke-DesignerStep 'dump' @('/DumpCfg', $OutputPath, '-Extension', $extensionName)
if (!(Test-Path -LiteralPath $OutputPath) -or (Get-Item -LiteralPath $OutputPath).Length -eq 0) {
    throw 'CFE не получен. Сборка не подтверждена.'
}
$hash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText("$OutputPath.sha256", "$hash  $(Split-Path $OutputPath -Leaf)" + [Environment]::NewLine,
    (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Получен CFE: $OutputPath"
Write-Host 'Это сборка кандидата. Проверьте все журналы, применимость и первый обмен в тестовой базе по инструкции.'
