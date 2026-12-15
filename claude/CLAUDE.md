@~/.claude/CLAUDE.local.md
@~/dotfiles/agents/AGENTS.md

# Claude Code Settings

ツール共通の指示は `agents/AGENTS.md` (上で import)。ここには Claude Code 専用の記述だけを置く。

## Behavior

- **Improvements**: 運用や設計の改善は skills / CLAUDE.md / rules に反映する。memory には個人/一時情報のみ残す。ツール共通の内容は `agents/AGENTS.md` に書く

## Worktree Rule

- Worktree Rule (共通指示) の worktree 切り替えの提案と、前の作業の完了確認は `/wt` を invoke して行う
