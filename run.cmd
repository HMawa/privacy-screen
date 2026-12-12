@echo off
rem Privacy Screen - no cmd window (runtime log lives in the console window: 工具 -> 查看运行日志)
if exist "%~dp0silent-launch.exe" (
  start "" "%~dp0silent-launch.exe" %*
) else (
  start "" wscript.exe "%~dp0silent-launch.vbs" %*
)
