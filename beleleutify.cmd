@echo off
chcp 65001 >nul
title beleleutify
set "MPV=C:\Program Files\MPV Player\mpv.com"
set "YTDLP=C:\Users\Usuario\AppData\Local\Microsoft\WinGet\Packages\yt-dlp.yt-dlp_Microsoft.Winget.Source_8wekyb3d8bbwe\yt-dlp.exe"
if not exist "%MPV%" ( echo Falta o mpv. Rode: winget install shinchiro.mpv & pause & exit /b )
:loop
echo.
set "q="
set /p "q=Musica ou link (ENTER vazio = sair): "
if "%q%"=="" exit /b
echo %q%| findstr /i "^http" >nul && ( set "alvo=%q%" ) || ( set "alvo=ytdl://ytsearch:%q%" )
echo Tocando... (q = proxima/sair, espaco = pausa, 9/0 = volume)
"%MPV%" --no-video --no-config --term-osd-bar --ytdl-format=bestaudio/best "--script-opts=ytdl_hook-ytdl_path=%YTDLP%" --ytdl-raw-options=js-runtimes=node "%alvo%"
goto loop