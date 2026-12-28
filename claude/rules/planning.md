# Planning Documentation

- 設計思想・変更時の背景は `dotfiles/claude/docs/plan-system-design.md` を参照
- **Plan Group**: cwd が `CLAUDE.local.md` の `Plan Group` の mapping に一致すれば `~/.claude/plans/<group>/` に、一致しなければ `~/.claude/plans/` 直下に保存する。root 直下は **未整理 (inbox)** で、root に plan を置いたら、その repo の mapping を `CLAUDE.local.md` に足して group へ移す
- Naming conventions (3 types):
  - `plan-<topic>.md`: Implementation plan (How) - technical steps, task breakdown, file changes
  - `feature-<topic>.md`: Product requirements (What & Why) - user stories, acceptance criteria
  - `research-<topic>.md`: Research & investigation (What happened / What is it) - bug investigation, technology comparison, troubleshooting. Record investigation steps and findings as a log
- When you start working on a plan, register it: write the plan file path to `~/.claude/plans/.active/{session_id}`

## Frontmatter (required)

- Every plan/research file MUST start with YAML frontmatter:
  ```yaml
  ---
  topic: <kebab-case, ファイル名から prefix (plan-/feature-/research-) と .md を除いたもの>
  status: active | done | superseded
  updated: YYYY-MM-DD
  repos: [repo名, ...]   # 特定できる場合のみ。不明なら行ごと省略
  description: <日本語1行の内容サマリ>
  ---
  ```
- New file: `status: active`. Updating content: bump `updated` to today
- plan の作業が完了したら status を `done` に、別 plan に置き換えたら `superseded` に更新する

## Search Instead of Resume

- 新規作成前・過去の調査/計画を参照したい場面では、まず該当グループの `INDEX.md` を Read して topic を検索する
- 同 topic があれば新規作成せずそのファイルを UPDATE。該当グループに無ければ他グループの `INDEX.md` も確認する
- `INDEX.md` は hook (`plan-index.sh`) が自動生成する。手動編集しない

## Native Plan Mode Plans

- Claude Code 本体が plan mode で自動保存する plan (codename 命名の `*.md`) は `~/.claude/plans/` 直下に残り、INDEX にも未整理の件数にも入らない。`plansDirectory` 設定で別の場所へ分けることはできない (理由: `plan-system-design.md`)
- 残す価値がある native plan は命名規則に沿って rename + frontmatter を付与し、該当グループへ移動して取り込む
