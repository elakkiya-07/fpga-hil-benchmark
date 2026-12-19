@echo off
rem run_vip_sim.bat - simulate the COMPLETE block design (Zynq model + DMA + test block).
rem   First run vivado\create_project.tcl. Expected at the end: OVERALL : PASS
rem If your tools are in another folder, first run:  set AMD_TOOLS=D:\your\folder\2025.2
setlocal
set NoDefaultCurrentDirectoryInExePath=
if not defined AMD_TOOLS set AMD_TOOLS=C:\AMDDesignTools\2025.2
if not exist "%AMD_TOOLS%\Vivado\bin\vivado.bat" ( echo STOP: vivado not found in %AMD_TOOLS%. Set AMD_TOOLS. & exit /b 1 )
set REPO=%~dp0..
cd /d "%REPO%\build" || exit /b 1
call "%AMD_TOOLS%\Vivado\bin\vivado.bat" -mode batch -source "%REPO%\sim\run_vip_sim.tcl" || exit /b 1
call "%AMD_TOOLS%\Vivado\settings64.bat"
set XS=%REPO%\build\vivado\fpga_hil.sim\sim_1\behav\xsim
cd /d "%XS%" || exit /b 1
rem Vivado's scripts end with "exit", so each one is started with "cmd /c".
cmd /c "compile.bat"   || ( echo COMPILE FAILED & exit /b 1 )
cmd /c "elaborate.bat" || ( echo ELABORATE FAILED & exit /b 1 )
cmd /c "simulate.bat"  || ( echo SIMULATE FAILED & exit /b 1 )
findstr /R /C:"OVERALL *: PASS" simulate.log >nul || ( echo SIMULATION FAILED & exit /b 1 )
