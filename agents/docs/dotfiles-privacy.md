# Dotfiles Privacy の確認手順

dotfiles にコミットする前に行う。規則本体は `agents/AGENTS.md` の Dotfiles Privacy。

## 手順

- dotfiles 配下のファイルを編集・新規作成する際、コミット前に org 名・repo 名などの固有名詞が紛れていないか確認する
- `~/.claude/CLAUDE.local.md`・`~/.claude/local.json` など個人ローカル専用ファイル (gitignore 対象で dotfiles にコミットされない実データ) はこの規則の対象外。PJ 固有情報を記載してよい
- dotfiles 配下にテンプレートとして置く `claude/CLAUDE.local.md`・`claude/local.json` は空のテンプレートのまま維持し、実データ (org 名・repo 名) を書き込まない
- 確認は「見た目で org 名っぽいか」の目視判断だけに頼らない。`~/.claude/local.json` の `privacyTermsDeny` (org 名・repo 名・製品名・顧客名の配列。一般名詞に紛れる社内コードネームを含む) を対象に、変更差分を `claude-privacy-terms scan` に通して一致がないか機械的に確認する。照合は単語単位・大文字小文字無視で、語の中の `*` は任意の文字列 (英数字・`_`・`-`) に一致する。一致した行が出たら (exit 1) 直す
  ```bash
  git diff origin/main..HEAD | grep -a '^+' | claude-privacy-terms scan   # 未 push の全コミット。コミット前は git diff HEAD
  git log origin/main..HEAD --format=%B | claude-privacy-terms scan       # コミットメッセージも対象
  ```
- diff を絞る `grep` には必ず `-a` を付ける。制御文字を含むファイル (JS の区切り文字など) はバイナリとみなされ、`-a` が無いと一致しても行が出ずに見落とす
- `privacyTermsDeny` が未設定 (ファイルが無い・キーが無い・空) のときは、`scan` が標準エラーにその旨を出し、固有名詞の確認は対象なしとして先へ進む (止めない)
- 作業中に `privacyTermsDeny` に無い repo 名・顧客名に気づいたら、禁止リストに追記する。読み書きは `claude-privacy-terms` で行う (`deny <語>...` で禁止リストに追記、`allow <語>...` で「書いてよい語」として許容リストに入れる、`rm <語>...` で登録を消す。JSON を直接編集しない)
- 許容リスト (`privacyTermsAllow`) の語は候補に出なくなり、`scan` でも見逃す。禁止のパターンに一致した部分が許容の語にちょうど当たるときだけ見逃すので、禁止 `foo-*` の下で `foo-bar` だけ書いてよい、という指定ができる。誤検知が出たら、禁止を外さず許容に足すか、禁止のパターンを絞る (`scan --try '<語>'` で追記前に一致を試せる)
- コミット前の確認で、機械的に拾える未登録の候補も出す: `claude-privacy-terms candidates` (作業ディレクトリ直下の repo 名、remote の owner / repo、Plan Group、workRunner の対応表が出どころ)。空配列でなければ、禁止に追記するか許容するかをユーザーに確認してから `scan` に進む (Claude Code では `/privacy-terms` が提示と追記を行う)
- フルパスの確認も同様に機械的に行う。変更差分を `/Users/` および自分の OS ユーザー名 (`whoami` の結果) で grep し、一致が無いことを確認する。コマンド出力やログをそのままファイルに貼った際に紛れ込みやすい
