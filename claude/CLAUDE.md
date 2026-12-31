@~/.claude/CLAUDE.local.md
@~/dotfiles/agents/AGENTS.md

# Claude Code Settings

ツール共通の指示は `agents/AGENTS.md` (上で import)。ここには Claude Code 専用の記述だけを置く。

## Behavior

- **Improvements**: 運用や設計の改善は skills / CLAUDE.md / rules に反映する。memory には個人/一時情報のみ残す

## Worktree Rule

- Worktree Rule (共通指示) の worktree 切り替えの提案と、前の作業の完了確認は `/wt` を invoke して行う

## Subagent のモデル選択

subagent を起動するときは `model` を指定する (省略すると親のモデルを継ぎ、軽い作業まで高いモデルで動くため)。親のモデルではなく、委ねる作業の中身で選ぶ。下の 3 つから選ぶ。分類は目安で、当てはまれば親より高いモデルも選んでよい。

- **haiku**: 答えが決まっていて、結果をすぐ確かめられる作業 (場所を探す、ページの要約、抽出、決まった書式への転記)
- **sonnet** (迷ったらこれ): 進め方か完了条件がはっきりしている作業 (実装、テスト、コード調査、差分レビュー)
- **opus**: 答えが 1 つに決まらない、または誤りの損が大きい作業 (分析、設計、原因不明の不具合、認証・決済・データ移行のレビュー)

件数や差分の大きさだけでは上げない。結果が足りなければ、依頼文の不足を直すか 1 段上げる。ユーザーか skill の指定があればそれに従う。モデルを選べない起動 (fork など) は対象外。
