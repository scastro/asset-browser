@echo off
rem Starts the app.
rem GODOT can be set in local.bat, which git ignores. Otherwise the Godot on the PATH is used.
if exist "%~dp0local.bat" call "%~dp0local.bat"
if not defined GODOT for /f "delims=" %%G in ('where godot 2^>nul') do if not defined GODOT set "GODOT=%%G"
if not exist "%GODOT%" (
  echo Godot was not found. Set GODOT to its full path, in local.bat or as an environment variable.
  pause
  exit /b 1
)
start "" "%GODOT%" --path "%~dp0." --log-file "%~dp0log.txt"
