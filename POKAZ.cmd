@echo off
chcp 65001 >nul
cd /d "%~dp0"
"%ProgramFiles%\Git\bin\bash.exe" scripts/pokaz.sh
if not defined BEZ_PAUZY pause
