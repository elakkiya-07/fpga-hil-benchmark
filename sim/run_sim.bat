@echo off
rem run_sim.bat - simulate the test block alone with Vivado's simulator (no board, no project).
rem   Run from anywhere:  sim\run_sim.bat      Expected last line: ALL TESTS PASSED
rem If your tools are in another folder, first run:  set AMD_TOOLS=D:\your\folder\2025.2
setlocal
set NoDefaultCurrentDirectoryInExePath=
if not defined AMD_TOOLS set AMD_TOOLS=C:\AMDDesignTools\2025.2
set BIN=%AMD_TOOLS%\Vivado\bin
if not exist "%BIN%\xvlog.bat" ( echo STOP: xvlog not found in %BIN%. Set AMD_TOOLS. & exit /b 1 )
set REPO=%~dp0..
if not exist "%REPO%\build\sim" mkdir "%REPO%\build\sim"
cd /d "%REPO%\build\sim"
call "%BIN%\xvlog.bat" "%REPO%\rtl\adder_axis.v" "%REPO%\sim\tb_adder_axis.v" || exit /b 1
call "%BIN%\xelab.bat" tb_adder_axis -s tb_sim || exit /b 1
call "%BIN%\xsim.bat" tb_sim -R > run.log
type run.log
findstr /C:"ALL TESTS PASSED" run.log >nul || ( echo SIMULATION FAILED & exit /b 1 )
