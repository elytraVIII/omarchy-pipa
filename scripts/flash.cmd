@echo off
setlocal EnableExtensions EnableDelayedExpansion

REM Flashes Omarchy (pipa-alarm direct boot.img + ext4 rootfs) to Xiaomi Pad 6 (pipa).
REM
REM Usage:
REM   flash.cmd          Interactive flash (boot -> active boot slot, rootfs -> userdata)
REM   flash.cmd test     Safe test: fastboot boot boot.img without overwriting partitions
REM
REM Optional environment variables before running:
REM   set BOOT_PART=boot
REM   set ROOT_PART=userdata

set "SCRIPT_DIR=%~dp0"
if not defined BOOT_PART set "BOOT_PART=boot"
if not defined ROOT_PART set "ROOT_PART=userdata"
if not defined BOOT_IMG set "BOOT_IMG=%SCRIPT_DIR%boot.img"
if not defined ROOTFS_IMG set "ROOTFS_IMG=%SCRIPT_DIR%omarchy-pipa-rootfs.img"

where fastboot >nul 2>&1 || (
    echo ERROR: fastboot not found in PATH.
    pause
    exit /b 1
)

if not exist "%BOOT_IMG%" (
    echo ERROR: Missing boot image: "%BOOT_IMG%"
    pause
    exit /b 1
)

echo ^>^>^> Checking connected fastboot device...
fastboot getvar product 2>&1 | findstr /i pipa >nul || (
    echo ERROR: Device is not reporting product 'pipa' ^(or not in fastboot mode^).
    echo        Power off, hold Volume Down + Power, and try again.
    pause
    exit /b 1
)

if /i "%~1"=="test" (
    echo ^>^>^> Safe test boot: fastboot boot "%BOOT_IMG%"
    fastboot boot "%BOOT_IMG%" || (pause & exit /b 1)
    echo ^>^>^> Done.
    pause
    exit /b 0
)

if not exist "%ROOTFS_IMG%" (
    echo ERROR: Missing raw rootfs image: "%ROOTFS_IMG%"
    echo        First merge parts ^(if split^) and decompress omarchy-pipa-rootfs.img.zst
    echo        using 7-Zip / zstd so omarchy-pipa-rootfs.img is in the same folder.
    pause
    exit /b 1
)

echo.
echo ==============================================================
echo   Target device : Xiaomi Pad 6 ^(pipa^)
echo   Boot image    : %BOOT_IMG% -^> partition '%BOOT_PART%'
echo   Rootfs image  : %ROOTFS_IMG% -^> partition '%ROOT_PART%'
echo   WARNING       : Flashing '%ROOT_PART%' WILL ERASE all data on it!
if /i "%ROOT_PART%"=="userdata" (
    echo                   ^(This WIPES Android user data.^)
)
echo ==============================================================
echo.

set /p "CONFIRM=Type YES to flash: "
if not "%CONFIRM%"=="YES" (
    echo Aborted.
    pause
    exit /b 0
)

echo ^>^>^> ^(1/3^) Flashing boot.img -^> %BOOT_PART%
fastboot flash "%BOOT_PART%" "%BOOT_IMG%" || (pause & exit /b 1)

echo ^>^>^> ^(2/3^) Flashing omarchy-pipa-rootfs.img -^> %ROOT_PART% ^(DO NOT disconnect^)
fastboot flash "%ROOT_PART%" "%ROOTFS_IMG%" || (pause & exit /b 1)

echo ^>^>^> ^(3/3^) Rebooting...
fastboot reboot || (pause & exit /b 1)

echo ^>^>^> Flashing complete!
pause
