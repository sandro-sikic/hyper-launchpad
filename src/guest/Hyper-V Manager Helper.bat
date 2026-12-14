@echo off
rem Starts the Hyper-V Manager Helper window (it asks for administrator rights itself).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0HyperVManagerHelper.ps1"
