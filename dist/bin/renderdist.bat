@echo off
rem Bear distributed/queued job launcher (drop-in replacement for Beast's bin\renderdist.bat).
rem Executes locally through Bear while preserving the full 32-bit exit code.
setlocal
set "BEAR_BIN=%~dp0thebeast-64.exe"
if not exist "%BEAR_BIN%" set "BEAR_BIN=%~dp0thebeast.exe"
if not exist "%BEAR_BIN%" set "BEAR_BIN=%~dp0bear.exe"
"%BEAR_BIN%" --distributed %*
exit /b %ERRORLEVEL%
