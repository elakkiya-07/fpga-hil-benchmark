@echo off
rem load_board.bat - runs load_board.tcl with AMD's xsdb (local JTAG only).
rem   load_board.bat         -> load bitstream + run h2d_board.elf (board must be connected)
rem   load_board.bat check   -> only check that all files exist
rem If your tools are in another folder, first run:  set AMD_TOOLS=D:\your\folder\2025.2
setlocal
set NoDefaultCurrentDirectoryInExePath=
if not defined AMD_TOOLS set AMD_TOOLS=C:\AMDDesignTools\2025.2
if not exist "%AMD_TOOLS%\Vitis\bin\xsdb.bat" ( echo STOP: xsdb not found in %AMD_TOOLS%. Set AMD_TOOLS. & exit /b 1 )
call "%AMD_TOOLS%\Vitis\bin\xsdb.bat" "%~dp0load_board.tcl" %1
