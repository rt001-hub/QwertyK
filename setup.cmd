:: QwertyK v2.0
@echo off
chcp 866 >nul

:: указываем имя целевого скрипта рядом с батником
set "TARGET_PS1=%~dp0main.ps1"

:: запрос прав администратора
fltmc >nul 2>&1 || (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

:: проверка наличия файла и запуск
if exist "%TARGET_PS1%" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%TARGET_PS1%"
) else (
    echo Файл "%TARGET_PS1%" не найден!
    pause
)
exit /b
