@echo off
chcp 65001 >nul
setlocal
title QLVT - He Thong Quan Ly Vat Tu

cd /d "%~dp0qlvt-main"

if not exist ".venv\Scripts\python.exe" (
    echo [!] Chua co moi truong .venv, dang chuyen sang chay setup tu dong run.bat...
    call run.bat
    exit /b %errorlevel%
)

:: Tat tien trinh cu dang chiem cong 5000 (neu co) de tranh loi trung cong / cache cu
for /f "tokens=5" %%P in ('netstat -ano ^| findstr ":5000 " ^| findstr "LISTENING"') do (
    taskkill /F /PID %%P >nul 2>&1
)

echo ============================================================================
echo   QLVT - HE THONG QUAN LY NHAP / XUAT VAT TU
echo ============================================================================
echo   Dia chi Web        : http://127.0.0.1:5000
echo   Tai khoan Admin    : admin    / 123456
echo   Tai khoan NhanVien : nhanvien / 123456
echo   Nhan Ctrl + C de dung server.
echo ============================================================================
echo.

:: Mo trinh duyet sau 2 giay de Flask kip khoi dong
start "" /b cmd /c "timeout /t 2 /nobreak >nul & start http://127.0.0.1:5000"

".venv\Scripts\python.exe" -B main.py
pause
