@echo off
rem GameSpecTester launcher - double-click to run interactively, or drag a game .exe onto this file.
if "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GameSpecTester.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GameSpecTester.ps1" -GamePath "%~1"
)
pause
