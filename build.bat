@echo off
cd /d "%~dp0"
call "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat" >nul
cl /nologo /utf-8 /O1 /MT /W3 main.c /Fe:beleleutify.exe /link /Brepro /SUBSYSTEM:WINDOWS /MANIFEST:EMBED "/MANIFESTDEPENDENCY:type='win32' name='Microsoft.Windows.Common-Controls' version='6.0.0.0' processorArchitecture='*' publicKeyToken='6595b64144ccf1df' language='*'" user32.lib gdi32.lib comctl32.lib ws2_32.lib shell32.lib
del main.obj 2>nul
