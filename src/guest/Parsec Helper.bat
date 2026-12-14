@echo off
rem Starts the Parsec Helper window (it asks for administrator rights itself).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0ParsecHelper.ps1"
