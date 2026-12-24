# Task 管理 (claude-task)

- タスク状態は `claude-task` 経由でのみ読み書きする (`~/.claude/plans/.tasks/` を直接編集しない)
- 小回りの操作は `/hadou`: 依頼文で積む、番号 (`/hadou 20 23`) で起動する。枠まで作業を解放 (起動) するのは `/bankai` (`claude-task dispatch`)。確認待ちを枠から外して回し続けるのは `/bankai 限定解除` (`claude-task limit-release`)。PR の片付けと残件の差し戻しは `claude-task collect`、入口の issue を積むのは `claude-task intake`。解放・回収・入口の積み込みは T3 Code の workflow が定期実行する (定義は `t3/workflows/`。名前は「<積・仕・消・確>-<目的>」)。一覧は `claude-task ls` か GUI
- タスクには種別がある: 分析 (結論で閉じる。修正が要ると分かったら閉じずに `claude-task set T-<n> type=work` で作業に変えて同じ session で直す) / 作業 (PR 等で閉じる) / 依頼 (他者の返答待ち) / epic (ユースケースの親。子の順序は blocked_by)。定期実行はタスクにしない (T3 Code の workflow に定義を書く)
- 日付の待ちは文章ではなく日付ゲートで表す: 「x/y から着手」は `claude-task set T-<n> start_on=YYYY-MM-DD` (前日まで完全停止。起動も拒否)、「x/y まで保留」は `claude-task set T-<n> hold_until=YYYY-MM-DD` (当日まで催促しない。当日から「保留期限到来」として一覧の先頭に出る)。waiting_on や log に日付を書いて代用しない
- epic を担当する session は振り分けと進捗の親: `claude-task tree <epic>` で子と依存を把握し、子は `/hadou parent: <epic> ...` で積み、着手できる子の `/hadou <n>` をユーザーに提案する。自分では実装しない
- SessionStart に `Task: この session は T-<n> (<種別>) を担当` と出たら、その行の完了手順に従う (作業なら PR 作成時に `claude-task set T-<n> prs=<owner/repo#N>`、分析なら `claude-task done T-<n> <結論>`。分析から作業に変えたら `claude-task brief T-<n>` で手順を取り直す)。子 session (親 epic がある) は、派生したタスクを `/hadou parent: <epic> ...` で同じ epic に積む
- 作業タスクの進め方は SessionStart の `Task:` 行が指す skill に従う。既定は `/work-to-pr` (検証 → セルフレビュー → PR 作成 → PR コメント解決 → CI 確認をループで回し、直せるものは直し切って報告する)。repo 専用の完走 skill は `~/.claude/local.json` の `workRunner` で対応付ける (`claude-task brief` が照合する)。確認は挟まず、合意が要る場面だけ聞き返す (`Task:` 行に「限定解除中: 自走」とあれば、その指示を優先して聞き返さない)。マージはしない
- 完了 (PR が merge 済み、または PR の無い作業が終わった) したら、次の順で片付けて終える
  1. worktree 内にいれば `ExitWorktree` (action: keep) で本体に戻る (cwd が worktree 内のままだと片付けが走らない)
  2. 残す結論・知見があれば、先に plan (`research-<topic>.md` 等) か issue / PR に書く (タスクは done / drop した時点でファイルごと消える。result は出力に出るだけで保存されない)
  3. `claude-task done T-<n> [結論や成果物の URL・plan のパス]` (merge 済みの branch と worktree はここで `delete_git_merged_branch.sh` が消す)
  4. 出力で worktree が残っていないか確認し、「完了・片付け済み」と報告して終える
- 設計思想は `dotfiles/claude/docs/task-system-design.md`
