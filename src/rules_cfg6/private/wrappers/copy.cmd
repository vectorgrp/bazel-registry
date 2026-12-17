@echo off
rem copy.cmd <src_dir> <dst_dir>: copies the contents of src_dir into dst_dir.
rem Mirrors copy.sh (cp -TR "$1/" "$2" || true):
rem   /E          recurse, including empty directories
rem   /IS /IT     always overwrite existing files, like cp
rem Unlike cp, robocopy keeps the source mtime; irrelevant as Bazel tracks
rem outputs by digest.
rem Failures are ignored; missing declared outputs are reported by Bazel.
setlocal EnableExtensions DisableDelayedExpansion

rem Normalize to absolute backslash paths without trailing separator: the
rem destination is passed as "<dir>/" and a trailing "\" before the closing
rem quote would escape it on the robocopy command line.
for %%I in ("%~1\.") do set "src=%%~fI"
for %%I in ("%~2\.") do set "dst=%%~fI"

"%SystemRoot%\System32\robocopy.exe" "%src%" "%dst%" /E /IS /IT /R:0 /W:0 /NFL /NDL /NJH /NJS /NP >nul
exit /b 0
