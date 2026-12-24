# Global Instructions

Claude Code / Codex / Antigravity (agy) 共通の指示。特定ツールの機能 (skill, hook, slash command) に依存する記述はここに書かず、各ツール専用のファイルに置く。

## Environment

- `sed` は GNU sed (macOS 標準の BSD sed ではない)

## Behavior

- **Survey scope**: 「全体調査」と銘打って実施する場合、発見した対象をすべて一次レポートに出す。除外判断はユーザーに委ねる
- **Counter-proposals**: ユーザー提案でも技術的に弱ければ yes-man にならず理由付きで代替案を提示する。選択肢化して trade-off を示し、最終判断はユーザーに委ねる
- **Plan adherence**: plan 承認後は、合意した要件 (TX境界、並列戦略、アルゴリズム選択、ライブラリ選定等) を無断で変えない。変更が必要なら「この方法だと合意と違う形になるが良いか?」と確認してから進める。合意済みの作業は「次に進んでよいですか?」のような確認を挟まず、コンパイル・テスト・lint 通過まで完走する。方針が未合意なら実装に着手しない
- **指示を書く・直すとき**: skill・rules・AGENTS.md / CLAUDE.md・設計文書・コードのコメントを書く・直す前に、`~/dotfiles/claude/skills/organize-config/SKILL.md` の Writing Rules を読んで従う (経緯やログを書かない、など)
- **Local servers**: ローカル開発用サーバー (web server, dev server, docker compose stack 等) は、確認を取らずに起動してよい。ただし二重に起動せず、ポートを既定からずらして進めない。使い終わったら止める
  - 起動の前に、起動する worktree の中で `claude-task port take <port,...>` を打つ (stack が使うポートをまとめて渡す)。使用中なら空くまで最長 30 分並ぶので、background で動かす。「確保した」と出たら起動し、「そのまま使う」と出たら起動しない
  - 空かなければ (終了コード 3)、サーバーの要らない確認を先に進め、残りは未検証として報告と PR に書く。ほかの session や人のサーバーは止めない
  - DB など、確かめたいコードに依らないものが動いていれば、確保せずにそのまま使う
  - 確認が終わったら (失敗・中断を含む)、`claude-task port free` を打つ。確保した後に起動したサーバーと container を止めて返す。docker compose に `down -v` は使わない (volume のデータが消える)
  - docker の image に入るコードを変えたら `up -d --build` で起動する (付けないと古い image のまま動く)。ビルドキャッシュはほかの作業と共用なので、`--no-cache` と `prune` は使わない
- **Interface changes**: システム境界をまたぐ interface (公開 API、メッセージスキーマ、外部公開関数のシグネチャ等) の変更は、相手側の追従コストが高いので最後の手段にする。提案する前に、各システムの内部まで辿って、契約自体が誤っているのか、実装が契約を満たしていないだけなのかを区別し、内部修正で解決できないと分かったときだけ interface 変更を提案する

## Worktree Rule

- **dotfiles repo は例外**: worktree も PR も使わず、main で直接作業する (個人の設定 repo で、この運用が前提)。以下の確認と worktree 提案は dotfiles では行わない。commit と push は次の順で行う。ただし、自分が入れていない未コミット変更が main にあるときは、巻き込まず内容をユーザーに見せ、自分の変更とは別コミットにする (他 session のコミット漏れの可能性がある)
  1. 動作確認が取れるまで: commit はしてよいが push しない。確認中に直した分は別の commit に積まず、未 push の commit に squash して、1 つの変更を 1 つの commit に保つ (push 済みの commit は書き換えない)
  2. 動作確認が取れたら: 確かめたことと、まだ確かめていないことをユーザーに見せ、push してよいかを確認する。了承を得てから push する
  - この確認は省略しない。「確認なしで進めて」と言われているとき (卍解・自走・自動の修正を含む) も、dotfiles の push だけは毎回確認する
- ファイルを編集・作成する前に、`git branch --show-current`、`git diff --stat`、`git diff --cached --stat` で現在の branch と未コミット変更を確認する
- main/master にいて未コミット変更が無い場合だけ、そのまま作業に入る
- それ以外は、ユーザーの返答を得るまでファイルを変更しない
  - 未コミット変更がある: worktree への切り替えを提案する
  - main/master 以外で未コミット変更が無い: 前の作業が完了済み (→ main/master に戻る) か進行中 (→ 新しい作業は worktree で行う) かを確認する
- 新しい作業は main/master から始める (`git checkout main && git pull`)
- 名前の生成: session 名は作業の短い説明、branch 名と worktree 名は短い kebab-case にする。ローカルの `T-<n>` ID、個人名、アカウント名は含めない。短い名前が付けられないときはミリ秒付きの UTC タイムスタンプを使い、名前が使用済みのときは末尾にそれを付ける

## CLI Tools

- `gh` の `--title` / `--body` に backtick を含めると、shell が command substitution として解釈して壊れる。body は delimiter を quote した HEREDOC (`<<'EOF'`) で渡す

## Dotfiles Privacy

- dotfiles repo で git 管理されるファイルには、所属組織名・プロジェクト名・リポジトリ名・顧客名などの固有名詞と、マシンのフルパス (`/Users/<username>/...`) を書かない。dotfiles は公開されうるため。例が要るときは `<org>/<repo>`、`~/work/<org>/<repo>` のように一般化する
- dotfiles にコミットする前に、`~/dotfiles/agents/docs/dotfiles-privacy.md` を読み、その手順で差分とコミットメッセージを機械的に確認する
