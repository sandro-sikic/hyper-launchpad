@echo off
rem Starts the Hyper Launchpad Helper window (it asks for administrator rights itself).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0HyperLaunchpadHelper.ps1"
