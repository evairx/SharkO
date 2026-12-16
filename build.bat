@echo off
setlocal EnableExtensions
cd /d "%~dp0"

set "ARG1=%~1"
set "ARG2=%~2"
set "ARG3=%~3"

if "%ARG1%"=="" goto usage
if /i "%ARG1%"=="help" goto usage
if /i "%ARG1%"=="-h" goto usage
if /i "%ARG1%"=="--help" goto usage
if "%ARG1%"=="/?" goto usage
if /i "%ARG1%"=="translate" goto translate

set "BUILD_MODE=release"
set "LAUNCHER=0"
set "TARGET_PATH="

rem Arguments in any order: one app path, plus the words dev and/or launcher.
:parse_args
if "%~1"=="" goto parse_done
if /i "%~1"=="dev" (
    set "BUILD_MODE=dev"
) else if /i "%~1"=="launcher" (
    set "LAUNCHER=1"
) else if "%TARGET_PATH%"=="" (
    set "TARGET_PATH=%~1"
) else (
    echo Error: argumento no reconocido: "%~1"
    goto usage_err
)
shift
goto parse_args
:parse_done
if "%TARGET_PATH%"=="" goto usage_err

:normalize_target
set "TARGET_PATH=%TARGET_PATH:/=\%"
:strip_lead
if "%TARGET_PATH:~0,2%"==".\" if not "%TARGET_PATH:~2%"=="" (
    set "TARGET_PATH=%TARGET_PATH:~2%"
    goto strip_lead
)
:strip_trail
if "%TARGET_PATH%"=="" goto strip_done
if not "%TARGET_PATH:~-1%"=="\" goto strip_done
if "%TARGET_PATH:~1,2%"==":\" if "%TARGET_PATH:~3%"=="" goto strip_done
set "TARGET_PATH=%TARGET_PATH:~0,-1%"
goto strip_trail
:strip_done

if exist "%TARGET_PATH%\" goto resolve_dir
if exist "%TARGET_PATH%" goto resolve_file
echo Error: no existe la ruta "%TARGET_PATH%".
exit /b 1

:resolve_dir
for %%I in ("%TARGET_PATH%") do set "APP_NAME=%%~nxI"
if "%APP_NAME%"=="" set "APP_NAME=app"
if "%APP_NAME%"=="." set "APP_NAME=app"

if exist "%TARGET_PATH%\main.zig" (
    set "APP_FILE=%TARGET_PATH%\main.zig"
    goto build_app
)
if exist "%TARGET_PATH%\ui.zig" (
    set "APP_FILE=%TARGET_PATH%\ui.zig"
    goto build_app
)

set /a ZIG_COUNT=0
set "SINGLE_ZIG="
for %%F in ("%TARGET_PATH%\*.zig") do (
    set /a ZIG_COUNT+=1
    set "SINGLE_ZIG=%TARGET_PATH%\%%~nxF"
)
if %ZIG_COUNT%==1 (
    set "APP_FILE=%SINGLE_ZIG%"
    goto build_app
)
if %ZIG_COUNT%==0 (
    echo Error: no se encontro main.zig ni ui.zig en "%TARGET_PATH%".
    if exist "%TARGET_PATH%\index.html" echo Sugerencia: primero ejecuta build.bat translate "%TARGET_PATH%"
    exit /b 1
)
echo Error: hay varios archivos .zig en "%TARGET_PATH%" y ninguno es main.zig o ui.zig.
echo Indica el archivo exacto, por ejemplo: build.bat "%TARGET_PATH%\archivo.zig"
exit /b 1

:resolve_file
for %%I in ("%TARGET_PATH%") do (
    set "APP_EXT=%%~xI"
    set "APP_STEM=%%~nI"
    set "APP_DIR=%%~dpI"
)
if /i not "%APP_EXT%"==".zig" (
    echo Error: "%TARGET_PATH%" no es una carpeta ni un archivo .zig.
    if /i "%APP_EXT%"==".html" echo Para traducir HTML usa: build.bat translate "%TARGET_PATH%"
    exit /b 1
)
set "APP_FILE=%TARGET_PATH%"
set "APP_NAME=%APP_STEM%"
if /i "%APP_STEM%"=="main" goto name_from_parent
if /i "%APP_STEM%"=="ui" goto name_from_parent
goto build_app

:name_from_parent
if "%APP_DIR:~-1%"=="\" set "APP_DIR=%APP_DIR:~0,-1%"
for %%D in ("%APP_DIR%") do set "APP_NAME=%%~nxD"
if "%APP_NAME%"=="" set "APP_NAME=%APP_STEM%"

:build_app
call :find_zig || exit /b 1
if not exist bin mkdir bin
set "ZIG_APP=%APP_FILE:\=/%"
set "OUT_NAME=%APP_NAME%"
if /i "%BUILD_MODE%"=="dev" set "OUT_NAME=%APP_NAME%-dev"
set "DEV_FLAGS=-Ddevtools=false -Dperflog=false"
if /i "%BUILD_MODE%"=="dev" set "DEV_FLAGS=-Ddevtools=true -Dperflog=true"
rem APP_VERSION (major.minor.patch; CI reads it from the versions database) is the version launcher builds carry.
set "VERSION_FLAG="
if defined APP_VERSION set "VERSION_FLAG=-Dapp_version=%APP_VERSION%"
rem LAUNCHER_VERSION sets the exe's version on its own (default: APP_VERSION, as CI releases do).
if defined LAUNCHER_VERSION set "VERSION_FLAG=%VERSION_FLAG% -Dlauncher_version=%LAUNCHER_VERSION%"
if "%LAUNCHER%"=="1" goto build_launcher

"%ZIG%" build -Dapp="%ZIG_APP%" -Dname="%APP_NAME%" -Doptimize=ReleaseSmall -Dgui %DEV_FLAGS% --prefix .zig-out
if errorlevel 1 exit /b %errorlevel%
copy /y ".zig-out\bin\%APP_NAME%.exe" "bin\%OUT_NAME%.exe" >nul
if errorlevel 1 exit /b %errorlevel%
for %%F in ("bin\%OUT_NAME%.exe") do echo %%~F: %%~zF bytes
exit /b 0

rem Launcher: bin\<name>.exe is the first frame, bin\<name>.dll the app, bin\<name>.pak its models,
rem bin\<name>.engine.dll the local database.
:build_launcher
"%ZIG%" build -Dapp="%ZIG_APP%" -Dname="%OUT_NAME%" -Dlauncher=true %VERSION_FLAG% -Doptimize=ReleaseSmall -Dgui %DEV_FLAGS% --prefix .zig-out
if errorlevel 1 exit /b %errorlevel%
copy /y ".zig-out\bin\%OUT_NAME%.exe" "bin\%OUT_NAME%.exe" >nul
if errorlevel 1 exit /b %errorlevel%
copy /y ".zig-out\bin\%OUT_NAME%.dll" "bin\%OUT_NAME%.dll" >nul
if errorlevel 1 exit /b %errorlevel%
copy /y ".zig-out\bin\%OUT_NAME%.pak" "bin\%OUT_NAME%.pak" >nul
if errorlevel 1 exit /b %errorlevel%
rem The exe carries no engine.dll: it copies this one into latest\ (releases download it instead).
copy /y ".zig-out\bin\%OUT_NAME%.engine.dll" "bin\%OUT_NAME%.engine.dll" >nul
if errorlevel 1 exit /b %errorlevel%
for %%F in ("bin\%OUT_NAME%.exe" "bin\%OUT_NAME%.dll" "bin\%OUT_NAME%.pak" "bin\%OUT_NAME%.engine.dll") do echo %%~F: %%~zF bytes
exit /b 0

:translate
set "T_IN=%ARG2%"
set "ZIG_OUT=%ARG3%"
if "%T_IN%"=="" (
    set "HTML_IN=app-html\index.html"
    if "%ZIG_OUT%"=="" set "ZIG_OUT=app-html\ui.zig"
    goto run_translate
)

set "T_IN=%T_IN:/=\%"
:t_strip_lead
if "%T_IN:~0,2%"==".\" if not "%T_IN:~2%"=="" (
    set "T_IN=%T_IN:~2%"
    goto t_strip_lead
)
:t_strip_trail
if "%T_IN%"=="" goto t_strip_done
if not "%T_IN:~-1%"=="\" goto t_strip_done
if "%T_IN:~1,2%"==":\" if "%T_IN:~3%"=="" goto t_strip_done
set "T_IN=%T_IN:~0,-1%"
goto t_strip_trail
:t_strip_done

if exist "%T_IN%\" (
    set "HTML_IN=%T_IN%\index.html"
    if "%ZIG_OUT%"=="" set "ZIG_OUT=%T_IN%\ui.zig"
    goto run_translate
)

set "HTML_IN=%T_IN%"
if "%ZIG_OUT%"=="" (
    for %%I in ("%HTML_IN%") do (
        set "T_DIR=%%~dpI"
        set "T_STEM=%%~nI"
    )
    goto derive_zig_out
)
goto run_translate

:derive_zig_out
if /i "%T_STEM%"=="index" (
    set "ZIG_OUT=%T_DIR%ui.zig"
) else (
    set "ZIG_OUT=%T_DIR%%T_STEM%.zig"
)

:run_translate
if not exist "%HTML_IN%" (
    echo Error: no se encontro "%HTML_IN%".
    exit /b 1
)
set "ZIG_HTML=%HTML_IN:\=/%"
set "ZIG_OUT_SLASH=%ZIG_OUT:\=/%"

call :find_zig_quiet
if not errorlevel 1 (
    "%ZIG%" build html-to-zig -Dhtml="%ZIG_HTML%" -Dout="%ZIG_OUT_SLASH%" --prefix .zig-out
    if errorlevel 1 exit /b 1
    echo traducido: %HTML_IN% -^> %ZIG_OUT%
    exit /b 0
)

if exist ".zig-out\tools\html2zig.exe" (
    ".zig-out\tools\html2zig.exe" "%HTML_IN%" "%ZIG_OUT%"
    if errorlevel 1 exit /b 1
    echo traducido: %HTML_IN% -^> %ZIG_OUT%
    exit /b 0
)

call :find_zig
exit /b 1

:usage
echo Uso:
echo   build.bat ^<ruta^> [dev]                         Compila una app a bin\^<nombre^>.exe (o -dev.exe)
echo   build.bat dev ^<ruta^>                           Compila una app dev sin consola (F1/F2 + log)
echo   build.bat ^<ruta^> [dev] launcher                bin\^<nombre^>.exe (primer cuadro) + .dll (la app) + .pak (modelos)
echo   build.bat translate [ruta^|entrada.html] [salida.zig]
echo                                                  Traduce HTML a .zig editable (sin compilar .exe)
echo.
echo Ejemplos:
echo   build.bat "./app-html"                         app-html\ui.zig -^> bin\app-html.exe
echo   build.bat "./app-zig"                          app-zig\main.zig -^> bin\app-zig.exe
echo   build.bat "./app-html" dev                     app-html\ui.zig -^> bin\app-html-dev.exe
echo   build.bat app-html\ui.zig                      archivo .zig directo -^> bin\app-html.exe
echo   build.bat dev "./app-html" launcher            bin\app-html-dev.exe + .dll + .pak
echo   build.bat translate                            app-html\index.html -^> app-html\ui.zig
echo   build.bat translate "./app-html"               app-html\index.html -^> app-html\ui.zig
exit /b 0

:usage_err
call :usage
exit /b 2

:find_zig_quiet
if defined ZIG (
    if exist "%ZIG%" exit /b 0
)
where zig >nul 2>&1
if not errorlevel 1 (
    set "ZIG=zig"
    exit /b 0
)
rem Zig 0.14.1 toolchain installed in the LOCALAPPDATA zig-toolchain folder.
for %%P in (
    ".zig\zig.exe"
    "C:\Tools\zig\zig.exe"
    "C:\zig\zig.exe"
    "%LOCALAPPDATA%\Programs\zig\zig.exe"
    "%USERPROFILE%\scoop\shims\zig.exe"
    "%USERPROFILE%\scoop\apps\zig\current\zig.exe"
    "%LOCALAPPDATA%\zig-toolchain\zig-x86_64-windows-0.14.1\zig.exe"
    "%LOCALAPPDATA%\Microsoft\WinGet\Links\zig.exe"
) do (
    if exist "%%~P" (
        set "ZIG=%%~P"
        exit /b 0
    )
)
for %%R in (
    "."
    "tools"
    "C:\Tools"
    "C:"
    "C:\Program Files"
    "%LOCALAPPDATA%\Programs"
    "%USERPROFILE%"
    "%USERPROFILE%\Downloads"
) do (
    for /d %%D in ("%%~R\zig*") do (
        if exist "%%~D\zig.exe" (
            set "ZIG=%%~D\zig.exe"
            exit /b 0
        )
    )
)
if exist "%LOCALAPPDATA%\Microsoft\WinGet\Packages\" (
    for /d %%P in ("%LOCALAPPDATA%\Microsoft\WinGet\Packages\*zig*") do (
        if exist "%%~P\zig.exe" (
            set "ZIG=%%~P\zig.exe"
            exit /b 0
        )
        for /d %%D in ("%%~P\zig*") do (
            if exist "%%~D\zig.exe" (
                set "ZIG=%%~D\zig.exe"
                exit /b 0
            )
        )
    )
)
if exist "%LOCALAPPDATA%\Temp\commandcode\" (
    for /d %%W in ("%LOCALAPPDATA%\Temp\commandcode\*") do (
        for /d %%S in ("%%~W\*") do (
            if exist "%%~S\scratchpad\" (
                for /d %%Z in ("%%~S\scratchpad\zig*") do (
                    if exist "%%~Z\zig.exe" (
                        set "ZIG=%%~Z\zig.exe"
                        exit /b 0
                    )
                )
            )
        )
    )
)
exit /b 1

:find_zig
call :find_zig_quiet
if not errorlevel 1 exit /b 0
echo Error: no se encontro 'zig' en PATH.
echo Instala Zig 0.14.1 en PATH (ej: C:\Tools\zig\zig.exe) o define la variable ZIG con la ruta a zig.exe.
exit /b 1
