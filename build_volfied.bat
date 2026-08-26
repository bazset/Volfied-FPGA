@echo off
REM ============================================================================
REM  build_volfied.bat — compile Volfied for DE10-Nano (MiSTer)
REM  Quartus Lite 17.0 path as specified.
REM ============================================================================
setlocal

set QUARTUS=C:\intelFPGA_lite\17.0\quartus\bin64
set PROJECT=Volfied

if not exist "%QUARTUS%\quartus_sh.exe" (
    echo ERROR: Quartus not found at %QUARTUS%
    echo Edit QUARTUS= in this batch file if your install path differs.
    exit /b 1
)

echo.
echo === Volfied compile ===
echo Project : %PROJECT%.qpf
echo Quartus : %QUARTUS%
echo.

REM Full compile: analysis, synthesis, fitter, assembler, timing
"%QUARTUS%\quartus_sh.exe" --flow compile %PROJECT%
if errorlevel 1 (
    echo.
    echo BUILD FAILED.
    exit /b 1
)

echo.
echo === Build finished ===
if exist "output_files_volfied\%PROJECT%.rbf" (
    echo RBF: output_files_volfied\%PROJECT%.rbf
) else if exist "output_files\%PROJECT%.rbf" (
    echo RBF: output_files\%PROJECT%.rbf
) else (
    echo RBF path: check output_files* under this directory.
)

echo.
echo Copy the RBF to the MiSTer SD card and test the score tally.
echo Magenta tails = confirmed scanout underrun. Sticky scanout_underrun
echo can be wired to LED_USER in Volfied.sv if you want a front-panel flag.
endlocal
