#!/bin/bash

# 環境判定 (IS_INTERACTIVE / OS_NAME) は .bashrc の先頭で毎回行う。
# Claude Code の Bash tool は .bash_profile を読まず .bashrc のみ読むため、
# .bash_profile に置くと未定義 (OS_NAME) や親シェルからの継承値 (IS_INTERACTIVE) になる
if [[ "$-" == *i* ]]; then
  export IS_INTERACTIVE=true
else
  export IS_INTERACTIVE=false
fi
# Mac は組み込み変数で判定 (起動高速化のため uname | sed を避ける)
case "$OSTYPE" in
  darwin* ) OS_NAME=Darwin ;;
  * ) OS_NAME=$(uname -s | sed 's/[\.0-9-]//g') ;;
esac

if [[ "$IS_INTERACTIVE" == "true" ]]; then
  echo ------------
  echo read .bashrc
  echo OS_NAME=$OS_NAME `uname -m`
  echo ------------
fi

export LANG=ja_JP.UTF-8
export LESSCHARSET=utf-8

export GOPATH=~/work/go
[[ ! "$PATH" =~ work/go ]] && export PATH="$PATH:$GOPATH/bin"

# dotfiles/bin (claude-task 等)
# .bash_profile ではなく .bashrc に置く: Claude Code の Bash tool は .bashrc のみ読むため。
# tilde は引用符内で展開されないので $HOME を使う (リテラル "~" は bash 以外の exec で解決されない)
[[ ":$PATH:" != *":$HOME/dotfiles/bin:"* ]] && export PATH="$PATH:$HOME/dotfiles/bin"

export DOCKER_BUILDKIT=1
export COMPOSE_DOCKER_CLI_BUILD=1
export LESS='-x2 -FRX'

#########################
function MACRC(){
  # PATH before
  # TODO tmuxで重複するが、順番がかわるので宣言しなおし

  # homebrew
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
    export BREW_PREFIX="$HOMEBREW_PREFIX"
    export PATH="$BREW_PREFIX/sbin:$PATH"
  fi

  # bash@3.2 / git completion
  if [[ -n "$BREW_PREFIX" && "$IS_INTERACTIVE" == "true" ]]; then
    [[ -r "$BREW_PREFIX/etc/profile.d/bash_completion.sh" ]] && . "$BREW_PREFIX/etc/profile.d/bash_completion.sh"
    [[ -r "$BREW_PREFIX/opt/git/etc/bash_completion.d/git-completion.bash" ]] && . "$BREW_PREFIX/opt/git/etc/bash_completion.d/git-completion.bash"
  fi
  #[[ -r "$BREW_PREFIX/opt/git/etc/bash_completion.d/git-prompt.bash" ]] && . "$BREW_PREFIX/opt/git/etc/bash_completion.d/git-prompt.bash"

  # gcloud
  if [[ -n "$BREW_PREFIX" ]]; then
    export GCLOUD_HOME="$BREW_PREFIX/Caskroom/google-cloud-sdk/latest/google-cloud-sdk"
    [[ -f "$GCLOUD_HOME/path.bash.inc" && -r "$GCLOUD_HOME/path.bash.inc" ]] && . "$GCLOUD_HOME/path.bash.inc"
    if [[ "$IS_INTERACTIVE" == "true" && -f "$GCLOUD_HOME/completion.bash.inc" && -r "$GCLOUD_HOME/completion.bash.inc" ]]; then
      . "$GCLOUD_HOME/completion.bash.inc"
    fi
  fi

  # kubenetes
  if command -v kubectl >/dev/null 2>&1; then
    alias k="kubectl"
    # completion を読み込むかの判定
    if [[ "$IS_INTERACTIVE" == "true" ]]; then
      . <(kubectl completion bash)
      complete -o default -F __start_kubectl k
    fi
  fi
  if command -v kubectx >/dev/null 2>&1; then
    alias kx="kubectx"
  fi
  if command -v eksctl >/dev/null 2>&1; then
    if [[ "$IS_INTERACTIVE" == "true" ]]; then
      . <(eksctl completion bash)
    fi
  fi

  # mise
  # ver固定をbrewよりも優先させる
  # .node-version / .nvmrc / .python-version / .java-version / .sdkmanrc を読む
  export MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS="node,python,java,ruby"
  # 非interactiveは prompt hook が動かないため shims を PATH に追加
  # (shims は環境変数を設定しないため、JAVA_HOME 等は .bashrc_local で固定)
  local mise_shims="${MISE_DATA_DIR:-$HOME/.local/share/mise}/shims"
  if [[ "$IS_INTERACTIVE" == "true" ]]; then
    if command -v mise >/dev/null 2>&1; then
      eval "$(mise activate bash)"
    fi
  elif [[ -d "$mise_shims" ]] || command -v mise >/dev/null 2>&1; then
    export PATH="$mise_shims:$PATH"
  fi

  # direnv (prompt hook のため interactive のみ)
  if [[ "$IS_INTERACTIVE" == "true" ]] && command -v direnv >/dev/null 2>&1; then
    eval "$(direnv hook bash)"
  fi

  # coursier
  export "PATH=$HOME/Library/Application Support/Coursier/bin:$PATH"

  if [[ -n "$BREW_PREFIX" ]]; then
    # GNU
    export PATH="$BREW_PREFIX/opt/grep/libexec/gnubin:$PATH"
    export PATH="$BREW_PREFIX/opt/gnu-sed/libexec/gnubin:$PATH"
    export PATH="$BREW_PREFIX/opt/findutils/libexec/gnubin:$PATH"
    export PATH="$BREW_PREFIX/opt/coreutils/libexec/gnubin:$PATH"

    # openssl
    export PATH="$BREW_PREFIX/opt/openssl@1.1/bin:$PATH"
    export LDFLAGS="-L$BREW_PREFIX/opt/openssl@1.1/lib"
    export CPPFLAGS="-I$BREW_PREFIX/opt/openssl@1.1/include"
  fi
}

#########################
function WINRC(){
  export PROGRAMFILES86="$PROGRAMFILES (x86)"
  export JAVA_HOME=$PROGRAMFILES/Java/jdk

  # PATH before
  export PATH=$PROGRAMFILES/vim-kaoriya:$PATH
  export PATH=$PROGRAMFILES/Git/cmd:$PATH
  export PATH=$PROGRAMFILES/OpenSSH-Win64:$PATH
  #export PATH=$PROGRAMFILES/Amazon/AWSCLI:$PATH

  # PATH after
  export PATH=$PATH:$JAVA_HOME/bin
  export PATH=$PATH:$NVM_HOME
  export PATH=$PATH:$NVM_SYMLINK
  export PATH=$PATH:$PROGRAMFILES/Docker/Docker/Resources/bin

  # sed drive path
  TMP_DRIVE=$(echo $SYSTEMDRIVE | cut -c 1 | tr '[A-Z]' '[a-z]')
  export PATH=$(echo $PATH | sed "s#$SYSTEMDRIVE#/${TMP_DRIVE}#g" | sed "s#\\\\#/#g")

  # git completion
  echo TODO git completion

  # for windows alias
  alias ls='ls --color=auto --show-control-chars'
  alias ps1='powershell -ExecutionPolicy unrestricted'
}

#########################
# main

function PS1RC(){
  local COLOR_END='\[\033[0m\]'
  local COLOR_RED='\[\033[31m\]'
  local COLOR_GREEN='\[\033[32m\]'
  local COLOR_SYAN='\[\033[36m\]'
  local COLOR_LIGHT_GREEN='\[\033[1;32m\]'
  local COLOR_LIGHT_SYAN='\[\033[1;36m\]'
  local PS1_USER_HOST="${COLOR_SYAN}\u@\h${COLOR_END}"
  local PS1_DIR="${COLOR_RED}\w${COLOR_END}"
  local PS1_GIT=${COLOR_LIGHT_GREEN}"\$([ -d ./.git ] && git log --pretty='format:%C(auto)%d' -n 1 && printf \" \$(git config user.name) <\$(git config user.email)>\")"${COLOR_END}
  local PS1_INPUT_LINE='$ '
  export PS1="${PS1_USER_HOST} ${PS1_DIR}${PS1_GIT}\n${PS1_INPUT_LINE}"
}
PS1RC && unset PS1RC

alias lsa='ls -lah'
alias vi='vim -u NONE'

case "$OS_NAME" in
  "Darwin" ) MACRC && unset MACRC ;;
  "MSYS_NT" | "MINGW_NT" ) WINRC && unset WINRC ;;
esac

# Windows (Git Bash): ssh-agent 起動。旧 .bash_profile (ログインシェル) から移動。
# .bashrc は子シェルでも読まれるため、agent が居ない対話シェルでのみ起動する
case "$OS_NAME" in
  "MSYS_NT" | "MINGW_NT" )
    if [[ "$IS_INTERACTIVE" == "true" && -z "$SSH_AUTH_SOCK" ]] &&
      command -v ssh-agent >/dev/null 2>&1; then
      if ssh_agent_env=$(ssh-agent); then
        eval "$ssh_agent_env" >/dev/null
        if [[ -f "$HOME/.ssh/id_rsa" && -r "$HOME/.ssh/id_rsa" ]] &&
          command -v ssh-add.exe >/dev/null 2>&1; then
          ssh-add.exe "$HOME/.ssh/id_rsa" 2>/dev/null
        fi
      fi
      unset ssh_agent_env
    fi
    ;;
esac


# 秘密の値 (API キー等) は export せず、macOS のキーチェーンに置いて、使うコマンドにだけ渡す。
# export すると全てのシェルと子プロセス (AI agent の session を含む) の環境に常駐し、env 一発で漏れるため。
#   登録・更新: secret-set GEMINI_API_KEY          (値は端末で入力する。履歴にも引数にも残らない)
#   1 回だけ渡す: with-secret GEMINI_API_KEY -- <command> [args...]
#   常に渡す:   secret-wrap <command> GEMINI_API_KEY   (~/.bashrc_local に書く。<command> を包む関数ができる)
#   削除:       secret-rm GEMINI_API_KEY
secret-set() {
  [[ $# -eq 1 ]] || { echo "usage: secret-set NAME" >&2; return 2; }
  security add-generic-password -U -a "$USER" -s "env/$1" -w
}
secret-rm() {
  [[ $# -eq 1 ]] || { echo "usage: secret-rm NAME" >&2; return 2; }
  security delete-generic-password -a "$USER" -s "env/$1" >/dev/null
}
with-secret() {
  local names=() n v
  while [[ $# -gt 0 && "$1" != "--" ]]; do names+=("$1"); shift; done
  if [[ ${#names[@]} -eq 0 || $# -lt 2 ]]; then
    echo "usage: with-secret NAME [NAME...] -- command [args...]" >&2
    return 2
  fi
  shift
  (
    for n in "${names[@]}"; do
      v=$(security find-generic-password -a "$USER" -s "env/$n" -w 2>/dev/null) || {
        echo "with-secret: キーチェーンに $n がありません (secret-set $n で登録)" >&2
        exit 1
      }
      export "$n=$v"
    done
    "$@"
  )
}
secret-wrap() {
  [[ $# -ge 2 ]] || { echo "usage: secret-wrap COMMAND NAME [NAME...]" >&2; return 2; }
  local cmd=$1; shift
  eval "$cmd() { with-secret $* -- command $cmd \"\$@\"; }"
}

if [[ -f "$HOME/.bashrc_local" && -r "$HOME/.bashrc_local" ]]; then
  . "$HOME/.bashrc_local"
fi

export T3CODE_TELEMETRY_ENABLED=false
export AGY_CLI_FORCE_FILE_TOKEN_STORAGE=true

# TTS (Claude Code / Codex / AGY 音声報告: ~/.bashrc_local や実行時環境変数で未設定のもののみ既定値を補完)
export CLAUDE_SAY_ENABLED="${CLAUDE_SAY_ENABLED:-false}"
export CODEX_SAY_ENABLED="${CODEX_SAY_ENABLED:-false}"
export AGY_SAY_ENABLED="${AGY_SAY_ENABLED:-false}"
export TTS_ENGINE="${TTS_ENGINE:-}"
export TTS_MODEL="${TTS_MODEL:-gemini-flash-lite-latest}"
export TTS_LOG_FILE="${TTS_LOG_FILE:-}"
export AIVIS_SPEAKER="${AIVIS_SPEAKER:-}"
export AIVIS_STYLE_MAP="${AIVIS_STYLE_MAP:-}"
export AIVIS_INTONATION_MAP="${AIVIS_INTONATION_MAP:-}"
export VOICEVOX_SPEAKER="${VOICEVOX_SPEAKER:-}"
# sample
# export PATH=$PATH:$SYSTEMDRIVE/opscode/chefdk/embedded/bin


# LocalStack
if [[ -f "$HOME/.localstack/localstack_setup.sh" && -r "$HOME/.localstack/localstack_setup.sh" ]]; then
  . "$HOME/.localstack/localstack_setup.sh"
fi
