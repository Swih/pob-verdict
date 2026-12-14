@echo off
rem Starts the MCP server on any Windows PC: with our own Node.js (%USERPROFILE%\.pob-verdict\node) or the PC's.
rem When there is none that works, launch.ps1 downloads it, or answers the client in our place to say what is wrong.
rem start.mjs exits with 79 for a Node.js that cannot run us, and 78 when it left the reason in problem.txt.
setlocal
if not defined POB_VERDICT_HOME set "POB_VERDICT_HOME=%USERPROFILE%\.pob-verdict"
set "OWN=%POB_VERDICT_HOME%\node\node.exe"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%OWN%" goto own
rem Only PATH: a node.exe in the player's current folder is not ours to run
set "NODE="
for %%N in (node.exe) do set "NODE=%%~$PATH:N"
if not defined NODE if exist "%ProgramFiles%\nodejs\node.exe" set "NODE=%ProgramFiles%\nodejs\node.exe"
if not defined NODE goto get
"%NODE%" "%~dp0start.mjs" %*
if %errorlevel%==79 goto get
if %errorlevel%==78 goto explain
exit /b %errorlevel%

:get
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0launch.ps1"
if errorlevel 1 exit /b 0

:own
"%OWN%" "%~dp0start.mjs" %*
if %errorlevel%==78 goto explain
if %errorlevel%==79 goto explain
exit /b %errorlevel%

:explain
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0launch.ps1" -Explain
exit /b 0
