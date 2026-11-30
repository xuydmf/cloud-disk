@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title Cloud Disk - Pull, Build and Start

cd /d "%~dp0"

echo ============================================================
echo   Cloud Disk 一键拉取、编译、启动
echo   项目目录: %CD%
echo ============================================================
echo.

where git >nul 2>&1
if errorlevel 1 (
    echo [错误] 未找到 git，请先安装 Git 并加入系统 PATH。
    goto :fail
)

where mvn >nul 2>&1
if errorlevel 1 (
    echo [错误] 未找到 mvn，请先安装 Maven 并加入系统 PATH。
    goto :fail
)

where java >nul 2>&1
if errorlevel 1 (
    echo [错误] 未找到 java，请先安装 JDK 8+ 并加入系统 PATH。
    goto :fail
)

echo [1/3] 正在拉取最新代码...
git pull --rebase --autostash
if errorlevel 1 (
    echo.
    echo [错误] 拉取最新代码失败，请检查网络、SSH 密钥或代码冲突。
    goto :fail
)
echo [1/3] 代码已更新至最新。
echo.

echo [2/3] 正在编译打包最新代码 (mvn clean package -DskipTests)...
call mvn clean package -DskipTests
if errorlevel 1 (
    echo.
    echo [错误] Maven 编译打包失败，请查看上方报错信息。
    goto :fail
)

set "JAR_FILE=target\cloud-disk.jar"
if not exist "%JAR_FILE%" (
    echo [错误] 未找到打包产物: %JAR_FILE%
    goto :fail
)
echo [2/3] 编译打包成功: %JAR_FILE%
echo.

set "APP_PORT=8080"
for /f "tokens=5" %%a in ('netstat -ano ^| findstr ":%APP_PORT% " ^| findstr "LISTENING"') do (
    if not "%%a"=="0" (
        echo [提示] 检测到端口 %APP_PORT% 已被进程 PID=%%a 占用，正在结束旧进程...
        taskkill /F /PID %%a >nul 2>&1
    )
)

echo [3/3] 正在启动云盘服务 (http://localhost:%APP_PORT%)...
echo ------------------------------------------------------------
java -Dfile.encoding=UTF-8 -jar "%JAR_FILE%"
set "EXIT_CODE=%ERRORLEVEL%"

echo.
echo ------------------------------------------------------------
echo [提示] 服务已停止，退出码: %EXIT_CODE%
pause
exit /b %EXIT_CODE%

:fail
echo.
pause
exit /b 1
