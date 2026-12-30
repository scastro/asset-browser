@echo off
rem Builds the apps for Windows and Mac into the "build" folder. Needs the export templates of the same Godot version.
rem "build.bat nopause" does not wait for a key at the end.
setlocal
rem GODOT can be set in local.bat, which git ignores. Otherwise the Godot on the PATH is used.
if exist "%~dp0local.bat" call "%~dp0local.bat"
if not defined GODOT for /f "delims=" %%G in ('where godot 2^>nul') do if not defined GODOT set "GODOT=%%G"
if not exist "%GODOT%" (
  echo Godot was not found. Set GODOT to its full path, in local.bat or as an environment variable.
  if not "%1"=="nopause" pause
  exit /b 1
)
cd /d "%~dp0"
if not exist build\windows mkdir build\windows
if not exist build\mac mkdir build\mac
if exist build\windows\AssetBrowser.exe del build\windows\AssetBrowser.exe
if exist build\windows\AssetBrowser.exe (
  echo The old app could not be replaced. Close Asset Browser and try again.
  if not "%1"=="nopause" pause
  exit /b 1
)
if exist build\mac\AssetBrowser.zip del build\mac\AssetBrowser.zip
echo Building for Windows
start "" /wait "%GODOT%" --headless --path . --export-release "Windows" build/windows/AssetBrowser.exe
echo Building for Mac
start "" /wait "%GODOT%" --headless --path . --export-release "macOS" build/mac/AssetBrowser.zip
set "RESULT=0"
if exist build\windows\AssetBrowser.exe (echo Done: build\windows\AssetBrowser.exe) else (echo The Windows build failed. Try Project, Export in the Godot editor to see why. & set "RESULT=1")
if exist build\mac\AssetBrowser.zip (echo Done: build\mac\AssetBrowser.zip) else (echo The Mac build failed. Try Project, Export in the Godot editor to see why. & set "RESULT=1")
if not "%1"=="nopause" pause
exit /b %RESULT%
