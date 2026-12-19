@echo off
if defined WSLENV (set "WSLENV=TERN_PANE:%WSLENV%") else set "WSLENV=TERN_PANE"
if /i "%~1"=="-NoLogo" shift
if "%~1"=="-c" (wsl.exe -e zsh -lic "%~2" & call exit /b %%ERRORLEVEL%%) else (wsl.exe & call exit /b %%ERRORLEVEL%%)
