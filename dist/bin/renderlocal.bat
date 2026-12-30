@echo off
rem Bear local job launcher (drop-in replacement for Beast's bin\renderlocal.bat).
rem Forwards all host arguments to Bear and preserves the full 32-bit exit code.
setlocal
set "BEAR_BIN=%~dp0thebeast-64.exe"
if not exist "%BEAR_BIN%" set "BEAR_BIN=%~dp0thebeast.exe"
if not exist "%BEAR_BIN%" set "BEAR_BIN=%~dp0bear.exe"
"%BEAR_BIN%" %*
exit /b %ERRORLEVEL%
