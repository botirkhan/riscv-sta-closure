@echo off
rem run_sim.bat - functional sign-off of all RTL variants in Vivado xsim (firmware built with zig cc)
rem needs: Vivado 2026.1, Python 3, pip install ziglang
cd /d "%~dp0"
if not exist run_logs mkdir run_logs
if exist "C:\AMDDesignTools\2026.1\Vivado\settings64.bat" call "C:\AMDDesignTools\2026.1\Vivado\settings64.bat"
python scripts\run_regression.py --sim xsim --cc zig %* > run_logs\run_sim.txt 2>&1
type run_logs\run_sim.txt
echo done > run_logs\SIM_DONE.txt
