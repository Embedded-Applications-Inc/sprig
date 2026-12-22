@echo off
rem Builds a release of Sprig for Windows x64:  dist\sprig-<version>-windows-x64.zip
rem and, with Inno Setup installed, its installer:  dist\sprig-<version>-windows-x64-setup.exe
rem It also deploys the unzipped app to _deploy\sprig (close Sprig there first).
rem Runs scripts\package_windows.ps1; see the Releases section of README.md for what it needs.
rem On Linux, run ./build.sh instead.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\package_windows.ps1" -DeployTo _deploy\sprig %*
exit /b %ERRORLEVEL%
