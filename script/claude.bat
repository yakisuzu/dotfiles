call :MAIN
exit /b

rem ------------------------------
:MAIN
  rem mkdir .claude
  if not exist "%USERPROFILE%\.claude" ( mkdir "%USERPROFILE%\.claude" )

  rem copy settings.json (copy base as template on first run; no jq available to merge)
  rem remove legacy symlink if present so settings.json becomes a regular file
  dir /a:l "%USERPROFILE%\.claude\settings.json" >nul 2>&1 && del "%USERPROFILE%\.claude\settings.json"
  call :COPY_NOT_EXISTS .\claude\settings.base.json .claude\settings.json

  rem mklink CLAUDE.md
  call :MKLINK .\claude\CLAUDE.md .claude\CLAUDE.md

  rem mklink hooks
  if exist "%USERPROFILE%\.claude\hooks" ( rmdir "%USERPROFILE%\.claude\hooks" )
  mklink /D "%USERPROFILE%\.claude\hooks" "%CD%\claude\hooks"

  rem mklink rules
  if exist "%USERPROFILE%\.claude\rules" ( rmdir "%USERPROFILE%\.claude\rules" )
  mklink /D "%USERPROFILE%\.claude\rules" "%CD%\claude\rules"

  rem mklink skills
  if exist "%USERPROFILE%\.claude\skills" ( rmdir "%USERPROFILE%\.claude\skills" )
  mklink /D "%USERPROFILE%\.claude\skills" "%CD%\claude\skills"

  rem copy CLAUDE.local.md
  call :COPY_NOT_EXISTS .\claude\CLAUDE.local.md .claude\CLAUDE.local.md

  rem copy local.json
  call :COPY_NOT_EXISTS .\claude\local.json .claude\local.json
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
