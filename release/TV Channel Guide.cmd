@echo off
rem TV Channel Guide - double-click to start it.
rem Each time, this makes (or refreshes) the TV Channel Guide shortcut in this folder and in the Start menu,
rem then starts TV Channel Guide from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start TV Channel Guide without a console window.
rem The execution-policy bypass applies to TV Channel Guide's own run only; no Windows settings are changed.
rem If TV Channel Guide doesn't open, run   "TV Channel Guide.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0TV-Channel-Guide.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-TVChannelGuideShortcut.ps1" -Launch
if errorlevel 1 pause
