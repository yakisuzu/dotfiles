call :MAIN
exit /b

rem ------------------------------
:MAIN
  rem mklink file
  call :MKLINK .\vim\_vimrc.vim _vimrc
  call :MKLINK .\vim\_vimrc_local.vim _vimrc_local
  call :MKLINK .\vim\_gvimrc.vim _gvimrc
  call :MKLINK .\vim\.ideavimrc .ideavimrc
  call :MKLINK .\vim\.vscodevimrc .vscodevimrc

  rem copy .fern_bookmark.json
  call :COPY_NOT_EXISTS .\vim\.fern_bookmark.json .fern_bookmark.json

  rem mklink dir
  if exist ".\vim\.vim" (
    if not exist "%USERPROFILE%\.vim" ( mkdir "%USERPROFILE%\.vim" )
    for /F "usebackq" %%i in (`dir /AD /B /S .\vim\.vim\*`) do (
      call :MKLINK_DIR %%i
    )
  )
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
:MKLINK_DIR
  set f_link=%USERPROFILE%\.vim\%~n1
  set f_dir=%~f1

  if exist "%f_link%" ( rmdir /s /q "%f_link%" )
  mklink /D "%f_link%" "%f_dir%"

  set f_link=
  set f_dir=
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
