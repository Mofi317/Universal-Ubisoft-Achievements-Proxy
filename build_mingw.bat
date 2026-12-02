@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

if not exist dist mkdir dist

echo ============================================================
echo   Universal Ubisoft Achievements Proxy (R1 + R2) - Builder
echo ============================================================
echo.

set "GPP64="
set "GPP32="

for %%C in (x86_64-w64-mingw32-g++.exe) do (
    for /f "delims=" %%P in ('where %%C 2^>nul') do if not defined GPP64 set "GPP64=%%P"
)
for %%C in (i686-w64-mingw32-g++.exe) do (
    for /f "delims=" %%P in ('where %%C 2^>nul') do if not defined GPP32 set "GPP32=%%P"
)
for /f "delims=" %%P in ('where g++.exe 2^>nul') do (
    for /f "delims=" %%M in ('"%%P" -dumpmachine 2^>nul') do (
        echo %%M | findstr /i "x86_64" >nul && if not defined GPP64 set "GPP64=%%P"
        echo %%M | findstr /i "i686 mingw32" >nul && if not defined GPP32 set "GPP32=%%P"
    )
)

for %%D in (
    "C:\msys64\ucrt64\bin"
    "C:\msys64\mingw64\bin"
    "C:\mingw64\bin"
    "C:\WinLibs\mingw64\bin"
    "C:\w64devkit\bin"
    "C:\Program Files\mingw-w64\mingw64\bin"
    "C:\ProgramData\mingw64\mingw64\bin"
    "%LOCALAPPDATA%\Microsoft\WinGet\Links"
    "%USERPROFILE%\scoop\apps\mingw\current\bin"
) do (
    if not defined GPP64 if exist "%%~D\g++.exe" (
        for /f "delims=" %%M in ('"%%~D\g++.exe" -dumpmachine 2^>nul') do (
            echo %%M | findstr /i "x86_64" >nul && set "GPP64=%%~D\g++.exe"
        )
    )
)

for %%D in (
    "C:\msys64\mingw32\bin"
    "C:\mingw32\bin"
    "C:\WinLibs\mingw32\bin"
    "C:\MinGW\bin"
    "C:\Program Files (x86)\mingw-w64\mingw32\bin"
    "%USERPROFILE%\scoop\apps\mingw\current\bin"
) do (
    if not defined GPP32 if exist "%%~D\g++.exe" (
        for /f "delims=" %%M in ('"%%~D\g++.exe" -dumpmachine 2^>nul') do (
            echo %%M | findstr /i "i686 i386 mingw32" >nul && set "GPP32=%%~D\g++.exe"
        )
    )
)

set "BUILT_COUNT=0"

if defined GPP64 (
    echo [64-bit] Compiler: !GPP64!
    for %%F in ("!GPP64!") do set "PATH=%%~dpF;%PATH%"

    "!GPP64!" -shared -O2 -static -static-libgcc -static-libstdc++ ^
        src\uplay_r1_proxy.cpp src\uplay_r1_proxy64.def ^
        -o dist\uplay_r1_proxy64.dll -lshell32 -lole32
    if errorlevel 1 (
        echo [ERROR] R1 64-bit build failed!
    ) else (
        echo [OK] dist\uplay_r1_proxy64.dll
        set /a BUILT_COUNT+=1
    )

    "!GPP64!" -shared -O2 -static -static-libgcc -static-libstdc++ ^
        src\uplay_r2_proxy.cpp src\uplay_r2_proxy64.def ^
        -o dist\uplay_r2_proxy64.dll -lshell32 -lole32
    if errorlevel 1 (
        echo [ERROR] R2 64-bit build failed!
    ) else (
        echo [OK] dist\uplay_r2_proxy64.dll
        set /a BUILT_COUNT+=1
    )
) else (
    echo [WARN] No 64-bit MinGW g++ found.
)

echo.

if defined GPP32 (
    echo [32-bit] Compiler: !GPP32!
    for %%F in ("!GPP32!") do set "PATH=%%~dpF;%PATH%"

    "!GPP32!" -m32 -shared -O2 -static -static-libgcc -static-libstdc++ ^
        src\uplay_r1_proxy.cpp src\uplay_r1_proxy32.def ^
        -o dist\uplay_r1_proxy32.dll -lshell32 -lole32 -Wl,--enable-stdcall-fixup
    if errorlevel 1 (
        echo [ERROR] R1 32-bit build failed!
    ) else (
        echo [OK] dist\uplay_r1_proxy32.dll
        set /a BUILT_COUNT+=1
    )

    "!GPP32!" -m32 -shared -O2 -static -static-libgcc -static-libstdc++ ^
        src\uplay_r2_proxy.cpp src\uplay_r2_proxy32.def ^
        -o dist\uplay_r2_proxy32.dll -lshell32 -lole32 -Wl,--enable-stdcall-fixup
    if errorlevel 1 (
        echo [ERROR] R2 32-bit build failed!
    ) else (
        echo [OK] dist\uplay_r2_proxy32.dll
        set /a BUILT_COUNT+=1
    )
) else (
    echo [WARN] No 32-bit MinGW g++ found.
)

echo.
if "!BUILT_COUNT!"=="0" (
    echo [ERROR] No DLLs were built! Install MSYS2 ^(mingw64 + mingw32^).
    pause
    exit /b 1
)

echo ============================================================
echo   Build complete! Built !BUILT_COUNT!/4 DLLs in "dist\"
echo ============================================================
pause
