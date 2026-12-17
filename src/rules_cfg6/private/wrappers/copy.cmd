@echo off
rem copy.cmd <src_dir> <dst_dir>: copies the contents of src_dir into dst_dir.
rem Failures are ignored; missing declared outputs are reported by Bazel.
setlocal EnableExtensions
set "src=%~1"
set "dst=%~2"
"%SystemRoot%\System32\robocopy.exe" "%src:/=\%" "%dst:/=\%" /E /R:0 /W:0 /NFL /NDL /NJH /NJS /NP >nul
exit /b 0
