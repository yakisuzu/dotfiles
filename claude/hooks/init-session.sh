#!/bin/bash
#
# SessionStart hook
#
# 1. PID→session_id マッピングを保存（tmux等の外部ツール参照用）
# 2. 担当タスク (claude-task) に session を紐付け、完了手順を注入
# 3. 古い追跡ファイルと、未変更の worktree の残骸を掃除
# 4. compact時はactive planの内容を注入。それ以外は plan INDEX を再生成し、INDEX・他 session の active plan・未整理の件数を出す
#
# 設計思想: plan は dotfiles/claude/docs/plan-system-design.md、タスク紐付けと worktree の掃除は
# dotfiles/claude/docs/task-system-design.md を読んでから変更すること。
#
set -euo pipefail

INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id')
TRIGGER=$(echo "$INPUT" | jq -r '.trigger // "new"')

PLANS_DIR="$HOME/.claude/plans"
SESSION_DIR="$PLANS_DIR/.sessions"
ACTIVE_DIR="$PLANS_DIR/.active"
SESSIONS_REGISTRY_DIR="$HOME/.claude/sessions"
mkdir -p "$SESSION_DIR" "$ACTIVE_DIR"

# --- session_id をPIDベースで記録（外部ツール参照用） ---
if [[ -n "$SESSION_ID" ]]; then
  echo "$SESSION_ID" > "$SESSION_DIR/$PPID"
fi
# --- タスク紐付け (claude-task) ---
# claude-task spawn / launch で起動した session を、そのタスクに紐付ける。
#   tmux: tmux new-window -e CLAUDE_TASK_ID=T-x で渡される環境変数から引く
#   T3 Code: 任意の環境変数を渡せないため、T3CODE_THREAD_ID (thread id) を t3_thread_id に持つタスクから引く
# adopt 済みの session も resume/compact 時に担当タスクを思い出せるよう session_id から逆引きする。
CLAUDE_TASK_BIN=$(command -v claude-task || echo "$HOME/dotfiles/bin/claude-task")
if [[ -n "$SESSION_ID" && -x "$CLAUDE_TASK_BIN" ]]; then
  TASK_ID="${CLAUDE_TASK_ID:-}"
  if [[ -z "$TASK_ID" && -n "${T3CODE_THREAD_ID:-}" && "$TRIGGER" != "compact" ]]; then
    TASK_ID=$("$CLAUDE_TASK_BIN" id-of-thread "$T3CODE_THREAD_ID" 2>/dev/null) || TASK_ID=""
  fi
  if [[ -n "$TASK_ID" && "$TRIGGER" != "compact" ]]; then
    TASK_SESSION_NAME=$(jq -r '.name // empty' "$HOME/.claude/sessions/$PPID.json" 2>/dev/null) || TASK_SESSION_NAME=""
    # T3 Code の session は thread id も渡す (session 終了後も移動先を残すため。tmux 等では空)
    "$CLAUDE_TASK_BIN" link "$TASK_ID" "$SESSION_ID" "$TASK_SESSION_NAME" "${T3CODE_THREAD_ID:-}" >/dev/null 2>&1 || TASK_ID=""
  fi
  [[ -n "$TASK_ID" ]] || TASK_ID=$("$CLAUDE_TASK_BIN" id-of-session "$SESSION_ID" 2>/dev/null) || TASK_ID=""
  if [[ -n "$TASK_ID" ]]; then
    # 完了の仕方は種別 (分析/作業/依頼/epic) で変わるため、文面は claude-task が決める
    "$CLAUDE_TASK_BIN" brief "$TASK_ID" 2>/dev/null || true
  fi
fi

# 24h超の古いファイルをcleanup
find "$SESSION_DIR" -type f -mmin +1440 -delete 2>/dev/null || true
# 7日超のactive plan残骸をcleanup
find "$ACTIVE_DIR" -type f -mtime +7 -delete 2>/dev/null || true

# --- worktree cleanup (残骸検出・削除) ---
# compact: セッション継続中のため対象外 / fork: 並行セッションの worktree を消すリスクがあるため対象外
# git 管理外の cwd: 掃除対象が無い (git/grep が失敗し pipefail で hook ごと落ちるのを防ぐ)
if [ "$TRIGGER" != "compact" ] && [ "$TRIGGER" != "fork" ] && git rev-parse --git-dir >/dev/null 2>&1; then
  # remote にも main / master にも無い commit を持つ branch は消さない (ここで消すと、取り込み待ちの作業が reflog にも残らず失われる)。
  # squash merge 済みで残ったものは delete_git_merged_branch.sh が PR と突き合わせて消す
  has_unsaved_commits() {
    local n
    # shellcheck disable=SC2046 # ref を 1 つずつの引数に分ける
    n=$(git rev-list --count "refs/heads/$1" --not --remotes $(git for-each-ref --format='%(refname)' refs/heads/main refs/heads/master) 2>/dev/null) || return 0
    [ "$n" != 0 ]
  }

  # 1. 参照切れ(ディレクトリ消失)の worktree エントリを掃除
  git worktree prune 2>/dev/null || true

  # 2. prune 後に残った worktree-* ブランチで、アクティブでないものを削除
  STALE_BRANCHES=()
  # detached HEAD のみだと branch 行が無く grep が no-match で落ちるため || true
  ACTIVE_WTS=$(git worktree list --porcelain 2>/dev/null | grep '^branch ' | sed 's|^branch refs/heads/||' || true)
  for branch in $(git branch --list 'worktree-*' --format='%(refname:short)' 2>/dev/null); do
    if ! echo "$ACTIVE_WTS" | grep -qx "$branch" && ! has_unsaved_commits "$branch"; then
      STALE_BRANCHES+=("$branch")
    fi
  done
  if [ ${#STALE_BRANCHES[@]} -gt 0 ]; then
    for b in "${STALE_BRANCHES[@]}"; do
      git branch -D "$b" 2>/dev/null || true
    done
    echo "Cleaned up stale worktree branches: ${STALE_BRANCHES[*]}"
  fi

  # 3. ディレクトリが残っている worktree-* を差分で判定
  # 生きている session が中で作業中の worktree は、未変更でも消さない
  # (claude-task はリポジトリのルートで子 session を起動し、子が起動後に EnterWorktree する。並列起動すると、
  #  未変更の直後に別 session の SessionStart がそれを消してしまうため)
  LIVE_CWDS=""
  for reg in "$SESSIONS_REGISTRY_DIR"/*.json; do
    [ -f "$reg" ] || continue
    reg_pid=$(jq -r '.pid // empty' "$reg" 2>/dev/null) || continue
    [ -n "$reg_pid" ] && kill -0 "$reg_pid" 2>/dev/null || continue
    LIVE_CWDS+="$(jq -r '.cwd // empty' "$reg" 2>/dev/null || true)"$'\n'
  done
  CLEANED_WTS=()
  DIRTY_WTS=()
  UNSAVED_WTS=()
  while IFS= read -r line; do
    wt_path=$(echo "$line" | awk '{print $1}')
    wt_branch=$(echo "$line" | sed 's/.*\[//;s/\]//')
    [[ "$wt_branch" != worktree-* ]] && continue
    if grep -qxF -e "$wt_path" <<<"$LIVE_CWDS" || grep -qF -e "$wt_path/" <<<"$LIVE_CWDS"; then
      continue
    fi
    if [ -z "$(git -C "$wt_path" status --porcelain 2>/dev/null)" ]; then
      if has_unsaved_commits "$wt_branch"; then
        UNSAVED_WTS+=("$wt_branch")
        continue
      fi
      git worktree remove "$wt_path" 2>/dev/null || true
      git branch -D "$wt_branch" 2>/dev/null || true
      CLEANED_WTS+=("$wt_branch")
    else
      DIRTY_WTS+=("$wt_branch ($wt_path)")
    fi
  done < <(git worktree list 2>/dev/null | tail -n +2)
  if [ ${#CLEANED_WTS[@]} -gt 0 ]; then
    echo "Auto-removed clean worktrees: ${CLEANED_WTS[*]}"
  fi
  if [ ${#UNSAVED_WTS[@]} -gt 0 ]; then
    echo "Kept worktrees with commits not pushed or merged: ${UNSAVED_WTS[*]}"
  fi
  if [ ${#DIRTY_WTS[@]} -gt 0 ]; then
    echo "⚠ Worktrees with uncommitted changes (manual cleanup needed): ${DIRTY_WTS[*]}"
  fi
fi

# --- active plan tracking ---
if [ "$TRIGGER" = "compact" ]; then
  ACTIVE_FILE="$ACTIVE_DIR/${SESSION_ID}"
  if [ -f "$ACTIVE_FILE" ]; then
    PLAN_PATH=$(cat "$ACTIVE_FILE")
    if [ -f "$PLAN_PATH" ]; then
      echo "## Active Plan: ${PLAN_PATH}"
      echo "## Session ID: ${SESSION_ID}"
      echo ""
      cat "$PLAN_PATH"
    fi
  fi
else
  echo "Session ID: ${SESSION_ID}"
  echo "To track your active plan, write the plan path to: $ACTIVE_DIR/${SESSION_ID}"

  # --- plan INDEX 再生成 (検索型オンデマンド参照の索引) ---
  "$HOME/.claude/hooks/plan-index.sh" || true

  # --- 自分以外のセッションの active plan を表示 ---
  for f in "$ACTIVE_DIR"/*; do
    [ -f "$f" ] || continue
    other_session_id=$(basename "$f")
    [ "$other_session_id" = "$SESSION_ID" ] && continue
    other_plan_path=$(cat "$f" 2>/dev/null || true)
    [ -n "$other_plan_path" ] && echo "Other session active plan: ${other_plan_path}"
  done

  # --- plan INDEX への導線 ---
  for index_file in "$PLANS_DIR"/INDEX.md "$PLANS_DIR"/*/INDEX.md; do
    [ -f "$index_file" ] && echo "Plan index: ${index_file}"
  done

  # --- root 直下の plan は未整理 (inbox)。残っていれば件数を通知し、group への振り分けを促す ---
  unsorted_count=$(find "$PLANS_DIR" -maxdepth 1 -type f \( -name "plan-*.md" -o -name "feature-*.md" -o -name "research-*.md" \) 2>/dev/null | wc -l | tr -d ' ')
  if [ "${unsorted_count:-0}" -gt 0 ]; then
    echo "Unsorted plans: ${unsorted_count} file(s) in ${PLANS_DIR}/ (root は未整理。CLAUDE.local.md の Plan Group に mapping を足して group へ移す)"
  fi

fi
