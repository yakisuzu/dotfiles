#!/bin/bash

# 設定は全て .bashrc に集約している (Claude Code の Bash tool は .bashrc のみ読むため)。
# ログインシェルでも .bashrc が読まれるようにするだけ
[ -f ~/.bashrc ] && . ~/.bashrc
