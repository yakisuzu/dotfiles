# 待ちと前提の書き方

- PR の前提・順序は PR 本文に、相手の PR / issue の番号つきで書く (例: 「前提: <org>/<repo>#N を先に merge」)。PR 一覧 (`claude-pr-board`) が本文・stacked の土台・blocked-by の issue から拾い、「前提待ち」に分ける
- タスクどうしの待ちは `claude-task` の blocked_by / waiting_on に書く
- 同一マシンの session の完了を待つときは SendMessage の `notify_when_idle` を使う (ポーリング禁止)
- 作業を別 session に切り出すときは `/delegate` を使う
