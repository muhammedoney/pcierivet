@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Create (if needed) the BFM-parameter VCU118 project, implement to route,
rem and write a post-impl functional netlist with PG239 stripped.
rem   fpga\vcu118\export_funcsim.cmd

set "SELF=%~nx0"
cd /d "%~dp0..\.."
if errorlevel 1 (
  echo ERROR: cannot cd to the repo root.
  call :pause_if_explorer
  exit /b 1
)

if not "%~1"=="" (
  echo Usage: %SELF%
  call :pause_if_explorer
  exit /b 1
)

set "LOG=fpga\vcu118\export_funcsim.log"
set "XPR=fpga\vcu118\build\bfm_funcsim\rivet_vcu118.xpr"
set "VIVADO_BAT="
if defined VIVADO_PATH if exist "%VIVADO_PATH%\bin\vivado.bat" (
  set "VIVADO_BAT=%VIVADO_PATH%\bin\vivado.bat"
)
if not defined VIVADO_BAT if defined XILINX_VIVADO if exist "%XILINX_VIVADO%\bin\vivado.bat" (
  set "VIVADO_BAT=%XILINX_VIVADO%\bin\vivado.bat"
)
if not defined VIVADO_BAT call :pick_where vivado.bat
if not defined VIVADO_BAT call :pick_where vivado
if not defined VIVADO_BAT call :pick_tree "C:\Xilinx\Vivado"
if not defined VIVADO_BAT call :pick_tree "D:\Xilinx\Vivado"
if not defined VIVADO_BAT call :pick_tree "%ProgramFiles%\Xilinx\Vivado"
if not defined VIVADO_BAT call :pick_tree "%ProgramFiles(x86)%\Xilinx\Vivado"
if not defined VIVADO_BAT (
  echo ERROR: vivado.bat not found.
  echo Set VIVADO_PATH or XILINX_VIVADO to the Vivado install root.
  call :pause_if_explorer
  exit /b 1
)

echo Using %VIVADO_BAT%
if not exist "%XPR%" (
  echo Creating BFM funcsim project...
  call "%VIVADO_BAT%" -mode batch -source "fpga\vcu118\create_project.tcl" -tclargs bfm_funcsim
  if errorlevel 1 (
    echo ERROR: create_project bfm_funcsim failed
    call :pause_if_explorer
    exit /b 1
  )
)

echo Log: %LOG%
call "%VIVADO_BAT%" -mode batch -source "fpga\vcu118\export_funcsim.tcl" -nojournal -log "%LOG%"
findstr /R /C:"^PASS: funcsim netlist" "%LOG%" >nul
if errorlevel 1 (
  echo FAILED - see %LOG%
  call :pause_if_explorer
  exit /b 1
)
echo PASS: funcsim netlist. See %LOG%
exit /b 0

:pick_where
for /f "delims=" %%P in ('where %1 2^>nul') do (
  if not defined VIVADO_BAT set "VIVADO_BAT=%%P"
)
goto :eof

:pick_tree
if not exist "%~1\" goto :eof
for /f "delims=" %%D in ('dir /b /ad /o-n "%~1" 2^>nul') do (
  if not defined VIVADO_BAT if exist "%~1\%%D\bin\vivado.bat" (
    set "VIVADO_BAT=%~1\%%D\bin\vivado.bat"
  )
)
goto :eof

:pause_if_explorer
if /I "%RIVET_NO_PAUSE%"=="1" goto :eof
echo %CMDCMDLINE% | findstr /i /c:"/c" | findstr /i /c:"%SELF%" >nul
if errorlevel 1 goto :eof
echo.
echo Press any key to close.
pause >nul
goto :eof
