@echo off
setlocal DisableDelayedExpansion
set "ERRORLEVEL="
where node >nul 2>nul || (
  echo Error: install Node.js 20 or newer and add node to PATH. 1>&2
  exit /b 1
)
call node -e "process.exit(Number(process.versions.node.split('.')[0]) >= 20 ? 0 : 1)" || (
  echo Error: octopus requires Node.js 20 or newer. 1>&2
  exit /b 1
)
for %%I in ("%~dp0..") do set "PLUGIN_DIR=%%~fI"
node "%~dp0..\runtime\cli.mjs" %*
exit /b %ERRORLEVEL%
