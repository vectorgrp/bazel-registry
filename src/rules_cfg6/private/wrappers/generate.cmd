@echo off
rem Runs DaVinci Configurator generation on a writable copy of the project.
rem
rem Fixed parameters are passed via environment
rem   CFG6_DVCFG_EXE     path to the dvcfg cli executable
rem   CFG6_PROJECT_DIR   project root directory
rem   CFG6_BSW_PKG_DIR   bsw package root directory
rem   CFG6_COMMAND       dvcfg command (e.g. "project generate")
rem   CFG6_OUTPUT_DIR    output directory
rem All arguments are forwarded verbatim to dvcfg.
setlocal EnableExtensions DisableDelayedExpansion

set "PATH=%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\WindowsPowerShell\v1.0;%PATH%"
set "OS=Windows"

for %%I in ("%CFG6_DVCFG_EXE%") do set "dvcfg_exe=%%~fI"
for %%I in ("%CFG6_PROJECT_DIR%") do set "project_dir=%%~fI"
for %%I in ("%CFG6_BSW_PKG_DIR%") do set "bsw_pkg_dir=%%~fI"
for %%I in ("%CFG6_OUTPUT_DIR%") do set "output_dir=%%~fI"
set "command=%CFG6_COMMAND%"

if not defined TEMP set "TEMP=%TMP%"
if not defined TEMP (
    echo error: neither TEMP nor TMP is set 1>&2
    exit /b 1
)

:mktemp
set "tmp_dir=%TEMP%\cfg6_%RANDOM%%RANDOM%"
if exist "%tmp_dir%" goto :mktemp
mkdir "%tmp_dir%" || exit /b 1

rem Copy project to writable location in tmp_dir, the sip is used in place
set "tmp_project_dir=%tmp_dir%\project\deep\ly\nest\ed"
call :copy_tree "%project_dir%" "%tmp_project_dir%" || goto :fail

if defined DVCFG_CACHE_CONFIG_LOCATION (
    rem copy to tmp location as cfg6 is not able to dereference symlinks
    call :copy_tree "%DVCFG_CACHE_CONFIG_LOCATION%" "%tmp_dir%\cache" || goto :fail
    set "DVCFG_CACHE_CONFIG_LOCATION=%tmp_dir%\cache"
)

rem Create fake home/appdata directory
set "fakehome=%tmp_dir%\fakehome"
mkdir "%fakehome%" || goto :fail
set "USER=nobody"
set "HOME=%fakehome%"
set "LOCALAPPDATA=%fakehome%"
set "APPDATA=%fakehome%"
set "DVCFG_JVM_ARGS=-Duser.home=%fakehome% %EXTRA_JVM_ARGS%"
set "JAVA_OPTS=-Duser.home=%fakehome% %EXTRA_JVM_ARGS%"

call "%dvcfg_exe%" %command% -p "%tmp_project_dir%" -b "%bsw_pkg_dir%" -o "%output_dir%" --no-save %*
set "rc=%ERRORLEVEL%"
if not "%rc%"=="0" goto :cleanup

rem Redact generation date
set "CFG6_REDACT_DIR=%output_dir%"
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ^
    "$ErrorActionPreference = 'Stop';" ^
    "$enc = [Text.Encoding]::GetEncoding(28591);" ^
    "Get-ChildItem -LiteralPath $env:CFG6_REDACT_DIR -Recurse -File | Where-Object { $_.Extension -in '.c', '.h', '.lsl' } | ForEach-Object {" ^
    "  $old = [IO.File]::ReadAllText($_.FullName, $enc);" ^
    "  $new = [regex]::Replace($old, '\*[ \t]*Generation Time:[^\r\n]*', '*   Generation Time: REDACTED');" ^
    "  $new = [regex]::Replace($new, '\**  DATE, TIME[ \t]*:[^\r\n]*', '**  DATE, TIME: REDACTED');" ^
    "  if ($new -cne $old) { [IO.File]::WriteAllText($_.FullName, $new, $enc) }" ^
    "}"
set "rc=%ERRORLEVEL%"

:cleanup
call "%dvcfg_exe%" stop -p "%tmp_project_dir%" --force >nul 2>&1
rmdir /s /q "%tmp_dir%" >nul 2>&1
exit /b %rc%

:fail
set "rc=1"
goto :cleanup

rem copy_tree <src> <dst>: copies the contents of src into dst (created if
rem missing), dereferencing links and clearing the read-only attribute.
:copy_tree
for %%I in ("%~1\.") do set "ct_src=%%~fI"
for %%I in ("%~2\.") do set "ct_dst=%%~fI"
robocopy "%ct_src%" "%ct_dst%" /E /IS /IT /A-:R /R:0 /W:0 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 exit /b 1
exit /b 0
