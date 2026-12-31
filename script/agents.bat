call :MAIN
exit /b

rem ------------------------------
:MAIN
  rem codex
  if not exist "%USERPROFILE%\.codex" ( mkdir "%USERPROFILE%\.codex" )
  call :COPY_NOT_EXISTS .\codex\config.toml .codex\config.toml
  call :MKLINK .\codex\AGENTS.md .codex\AGENTS.md

  rem agy
  if not exist "%USERPROFILE%\.gemini\config" ( mkdir "%USERPROFILE%\.gemini\config" )
  call :MKLINK .\agy\hooks.json .gemini\config\hooks.json
  call :MKLINK .\agy\GEMINI.md .gemini\GEMINI.md

  rem t3 workflows
  if not exist "%USERPROFILE%\.t3" ( mkdir "%USERPROFILE%\.t3" )
  if exist "%USERPROFILE%\.t3\workflows" ( rmdir "%USERPROFILE%\.t3\workflows" )
  mklink /D "%USERPROFILE%\.t3\workflows" "%CD%\t3\workflows"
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

rem ------------------------------
:COPY_NOT_EXISTS
  set f_dest=%USERPROFILE%\%~2
  set f_src=%~dpnx1

  if exist "%f_dest%" ( exit /b )
  copy "%f_src%" "%f_dest%"

  set f_dest=
  set f_src=
exit /b
