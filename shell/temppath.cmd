@REM temppath integration helper for cmd.exe.
@REM Call this from your cmd startup script:
@REM   call "C:\path\to\temppath\shell\temppath.cmd"
@SETLOCAL
@IF DEFINED TEMPPATH_DIR (
    @SET "_TEMPPATH_ROOT=%TEMPPATH_DIR%"
) ELSE (
    @SET "_TEMPPATH_ROOT=%TEMP%\path"
)
@SET "_TEMPPATH_INTEGRATION=%_TEMPPATH_ROOT%\.temppath\integration.cmd"
@IF EXIST "%_TEMPPATH_INTEGRATION%" CALL "%_TEMPPATH_INTEGRATION%"
@ENDLOCAL & @SET "PATH=%PATH%"
