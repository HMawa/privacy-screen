@echo off
chcp 65001 >nul
rem Privacy Screen - open the graphical control panel
rem If an instance is already running, a dialog will point you to the tray icon instead.
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0privacy-screen.ps1" -Settings -HideConsole
