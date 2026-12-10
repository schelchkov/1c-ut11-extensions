@echo off
setlocal
cd /d "%~dp0"
set "tsdcsc=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%tsdcsc%" exit /b 1
set "qrcoder=%~dp0vendor\QRCoder.dll"
if not exist "%qrcoder%" exit /b 2
"%tsdcsc%" /nologo /target:winexe /platform:anycpu /reference:System.Web.Extensions.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Security.dll /reference:Microsoft.CSharp.dll /reference:"%qrcoder%" /out:TsdBridge.exe Bridge.cs Diagnostics.cs Program.cs
if errorlevel 1 exit /b 1
"%tsdcsc%" /nologo /target:winexe /platform:x86 /reference:System.Web.Extensions.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Security.dll /reference:Microsoft.CSharp.dll /reference:"%qrcoder%" /out:TsdBridge32.exe Bridge.cs Diagnostics.cs Program.cs
if errorlevel 1 exit /b 1
copy /y "%qrcoder%" QRCoder.dll >nul
