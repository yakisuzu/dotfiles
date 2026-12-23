#!/bin/sh

# stale な worktree のメタデータを掃除
git worktree prune

# マージ済みブランチを削除する (main/master/現在のブランチは対象外)
# worktree に checkout されているブランチは worktree ごと削除してから消す
git branch --merged | while IFS= read -r line; do
  marker=$(printf '%s' "$line" | cut -c1)
  branch=$(printf '%s' "$line" | sed 's/^..//')

  case "$branch" in
    main|master|"") continue ;;
  esac

  # 現在のブランチ (*) は削除しない
  [ "$marker" = "*" ] && continue

  # worktree に checkout されている (+) 場合は worktree を先に削除
  if [ "$marker" = "+" ]; then
    wt=$(git worktree list --porcelain | awk -v b="refs/heads/$branch" '
      /^worktree /{p=substr($0,10)}
      $0=="branch "b{print p}')
    if [ -n "$wt" ]; then
      if git worktree remove "$wt"; then
        echo "removed worktree: $wt ($branch)"
      else
        echo "skip: worktree に変更あり: $wt ($branch)" >&2
        continue
      fi
    fi
  fi

  git branch -d "$branch"
done

# 上の判定は手元の本体の branch が基準なので、本体が古い・別の branch にいるとき、squash merge のときに残る。
# 残った branch は、自分の merge 済み PR の head と突き合わせて消す (gh が使えなければ何もしない)
merged=$(gh pr list --author @me --state merged --limit 200 --json headRefName,headRefOid --jq '.[] | "\(.headRefOid) \(.headRefName)"' 2>/dev/null) || exit 0
main_wt=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
tab=$(printf '\t')
git for-each-ref --format="%(refname:short)$tab%(objectname)$tab%(upstream:lstrip=3)$tab%(worktreepath)" refs/heads | while IFS= read -r line; do
  branch=$(printf '%s' "$line" | cut -f1)
  tip=$(printf '%s' "$line" | cut -f2)
  upstream=$(printf '%s' "$line" | cut -f3)
  wt=$(printf '%s' "$line" | cut -f4)

  case "$branch" in
    main|master) continue ;;
  esac
  [ -n "$wt" ] && [ "$wt" = "$main_wt" ] && continue

  # PR の head と同じ commit か、同じ名前の PR の head に含まれる commit だけを消す (merge 後に足した commit は残す)
  hit=$(printf '%s\n' "$merged" | while read -r oid name; do
    if [ "$oid" = "$tip" ]; then echo 1; break; fi
    if [ "$name" = "$branch" ] || [ "$name" = "$upstream" ]; then
      git merge-base --is-ancestor "$tip" "$oid" 2>/dev/null && { echo 1; break; }
    fi
  done)
  [ -n "$hit" ] || continue

  # 変更あり・lock 中 (session が使っている) の worktree は git が拒否するので残る
  if [ -n "$wt" ]; then
    if git worktree remove "$wt" 2>/dev/null; then
      echo "removed worktree: $wt ($branch)"
    else
      echo "skip: worktree に変更あり・使用中: $wt ($branch)" >&2
      continue
    fi
  fi
  git branch -D "$branch"
done
