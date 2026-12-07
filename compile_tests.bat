@echo off
REM Phase 7A step 4 - compile every test individually.
REM A test that does not compile is FAIL, not a warning.
REM
REM UNVERIFIED. Written without a Windows machine. Two known pitfalls are
REM handled explicitly below:
REM   1. metaeditor64.exe writes /log: output as UTF-16LE. findstr is unreliable
REM      on UTF-16 and will often match nothing, which would make every test
REM      look like a FAIL. We read the log through PowerShell, which handles it.
REM   2. A .bat is read by cmd.exe in the console codepage, so this file is
REM      ASCII-only by design. No em dashes, no accents.
setlocal enabledelayedexpansion
set ME=metaeditor64.exe
set REPO=%~dp0
set REPO=%REPO:~0,-1%
set FAILED=0
set OK=0
set NOLOG=0

echo === compiling tests in %REPO%\Tests ===
echo.

for %%T in ("%REPO%\Tests\*.mq5") do (
  set LOG=%REPO%\Tests\%%~nT.compile.log
  if exist "!LOG!" del "!LOG!"

  "%ME%" /compile:"%%~fT" /log:"!LOG!" /inc:"%REPO%" /s

  set RESULT=
  if exist "!LOG!" (
    REM PowerShell decodes UTF-16 correctly; findstr does not.
    for /f "usebackq delims=" %%L in (`powershell -NoProfile -Command "$m=(Get-Content -Raw -Encoding Unicode '!LOG!'); if($m -match '(\d+)\s+errors?'){[int]$matches[1]}else{-1}"`) do set RESULT=%%L
  )

  if "!RESULT!"=="0" (
    echo [OK]    %%~nT
    set /a OK+=1
  ) else if "!RESULT!"=="" (
    echo [NO LOG] %%~nT   - metaeditor produced no log; treat as FAIL
    set /a FAILED+=1
  ) else if "!RESULT!"=="-1" (
    echo [PARSE] %%~nT   - log unreadable; open it by hand
    set /a FAILED+=1
  ) else (
    echo [FAIL]  %%~nT   - !RESULT! errors
    powershell -NoProfile -Command "Get-Content -Encoding Unicode '!LOG!' | Select-String -Pattern 'error' | Select-Object -First 8 | ForEach-Object { '      ' + $_.Line }"
    set /a FAILED+=1
  )
)

echo.
echo === %OK% compiled clean, %FAILED% failed ===
echo Per-test logs: Tests\<name>.compile.log
echo.
echo NOTE: this checks the 'N errors' line only. It does not fail a test that
echo compiled with warnings. Re-run any [FAIL] by hand and read the log.
endlocal
