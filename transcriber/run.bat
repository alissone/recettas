@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "VENV_PY=%SCRIPT_DIR%.venv\Scripts\python.exe"

if not exist "%VENV_PY%" (
    echo Virtual environment not found. Run setup.bat first.
    pause
    exit /b 1
)

title Recettas transcriber
REM Tells worker.py that something will start it again after it exits.
set "WORKER_SUPERVISED=1"

:start
"%VENV_PY%" "%SCRIPT_DIR%worker.py"
set "CODE=%ERRORLEVEL%"
REM 75 = restart asked from the app (code_chat.RESTART_EXIT_CODE); 0 = Ctrl+C.
if "%CODE%"=="75" goto start
if "%CODE%"=="0" goto done
echo Worker stopped with code %CODE%. Starting again in 15 seconds...
REM ping instead of timeout: timeout fails when there is no console input.
ping -n 16 127.0.0.1 >nul
goto start

:done
pause
