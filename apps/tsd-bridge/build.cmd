@echo off
setlocal
cd /d "%~dp0"
set "tsdcsc=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%tsdcsc%" exit /b 1
"%tsdcsc%" /nologo /target:winexe /platform:anycpu /reference:System.Web.Extensions.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:Microsoft.CSharp.dll /out:TsdBridge.exe Bridge.cs Program.cs
if errorlevel 1 exit /b 1
"%tsdcsc%" /nologo /target:winexe /platform:x86 /reference:System.Web.Extensions.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:Microsoft.CSharp.dll /out:TsdBridge32.exe Bridge.cs Program.cs
