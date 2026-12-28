# Task 管理 (claude-task)

- タスク状態は `claude-task` 経由でのみ読み書きする (`~/.claude/plans/.tasks/` を直接編集しない)。一覧は `claude-task ls` か GUI
- 新しい作業に着手するのは、人が `/hadou` で指したときと卍解 (`/bankai`) 中だけ。優先度 1 の復旧だけは、卍解していなくても見張りが自動で始める (すぐ始めたくない件を 1 にしない)
- PR の片付けと残件の差し戻し (`claude-task collect`)、入口の issue の積み込み (`claude-task intake`)、卍解中の起動は、T3 Code の workflow (`t3/workflows/`) が定期実行する。定期実行はタスクにしない (workflow に定義を書く)
- 日付の待ちは文章ではなく日付ゲートで表す: 「x/y から着手」は `claude-task set T-<n> start_on=YYYY-MM-DD` (前日まで完全停止。起動も拒否)、「x/y まで保留」は `claude-task set T-<n> hold_until=YYYY-MM-DD` (当日まで催促しない。当日から「保留期限到来」として一覧の先頭に出る)
- SessionStart に `Task: この session は T-<n> (<種別>) を担当` と出たら、その行の進め方と完了手順に従う (種別を変えたら `claude-task brief T-<n>` で取り直す)。作業の既定の進め方は `/work-to-pr` で、repo 専用の完走 skill は `~/.claude/local.json` の `workRunner` で対応付ける
- 作業タスクは、起動のしかたに関係なく自走する: 確認は挟まず、保守的な案を選んで PR が ready になるまで完走し、元に戻せない操作と権限不足だけを人に残す。マージはしない
- 完了 (PR が merge 済み、または PR の無い作業が終わった) したら、次の順で片付けて終える
  1. worktree 内にいれば `ExitWorktree` (action: keep) で本体に戻る (cwd が worktree 内のままだと片付けが走らない)
  2. 残す結論・知見があれば、先に plan (`research-<topic>.md` 等) か issue / PR に書く (タスクは done / drop した時点でファイルごと消える。result は出力に出るだけで保存されない)
  3. `claude-task done T-<n> [結論や成果物の URL・plan のパス]` (merge 済みの branch と worktree はここで `delete_git_merged_branch.sh` が消す)
  4. 出力で worktree が残っていないか確認し、「完了・片付け済み」と報告して終える
- 設計思想は `dotfiles/claude/docs/task-system-design.md`
