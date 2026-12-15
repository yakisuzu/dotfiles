call :MAIN
exit /b

rem ------------------------------
:MAIN
  rem codex
  if not exist "%USERPROFILE%\.codex" ( mkdir "%USERPROFILE%\.codex" )
  call :MKLINK .\agents\AGENTS.md .codex\AGENTS.md

  rem agy
  if not exist "%USERPROFILE%\.gemini" ( mkdir "%USERPROFILE%\.gemini" )
  call :MKLINK .\agents\AGENTS.md .gemini\GEMINI.md
exit /b

rem ------------------------------
:MKLINK
  set f_link=%USERPROFILE%\%~2
  set f_file=%~dpnx1

  if exist "%f_link%" ( del "%f_link%" )
  mklink "%f_link%" "%f_file%"

  set f_link=
  set f_file=
exit /b
