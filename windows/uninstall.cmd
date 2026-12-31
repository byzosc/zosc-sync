@echo off
rem Double-click to remove OscSync. Asks for admin rights itself.
setlocal
if not exist "%~dp0uninstall.ps1" goto unzip
rem Runs from a copy that only you can change. A window with admin rights also does not see network drives, and PowerShell can't start files in folders with [brackets]
set "T=%TEMP%\OscSync-%RANDOM%%RANDOM%"
robocopy "%~dp0." "%T%\windows" /e /r:1 /w:1 >nul
if not exist "%T%\windows\uninstall.ps1" goto copy
set OSCSYNC_WAIT=1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%T%\windows\uninstall.ps1" %*
set "E=%errorlevel%"
rd /s /q "%T%" 2>nul
rem 2: the script has said what is wrong and waited for Enter
if not "%E%"=="0" if not "%E%"=="2" pause
exit /b %E%

:unzip
echo Unzip the whole folder first, then run uninstall.cmd from there.
pause
exit /b 1

:copy
echo Could not copy the files to "%T%".
pause
exit /b 1
