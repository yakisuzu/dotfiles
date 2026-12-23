// 確かめる (指示の見直し): 週に 1 回、この repo の指示を最上位のモデルで見直す。直しは別の agent が修正前と比べて監査し、悪くなった所は戻す。push と、決まりの意味が変わる案は人に渡す
// 何を見てどう直すかは skill (organize-config の review) が持つ。ここは、いつ・どの範囲を・どこまで進めるかだけを持つ
import { cli, MODEL, workHours } from "./_lib.ts";

// 週の最初に動ける時間に 1 回だけ動かす。終えられなかった週は 1 時間ごとに試し直し、3 回で諦める。
// 起動条件に曜日を書けず、間隔だけにすると、その時刻に Mac が止まっていた週は動かないため
const STATE = "$HOME/.local/state/instructions-review";
const BEGIN = `mkdir -p "${STATE}"; w=$(date -v-monday +%F 2>/dev/null || date -d "$(( $(date +%u) - 1 )) days ago" +%F); [ -e "${STATE}/$w.done" ] && { echo done; exit 0; }; n=$(cat "${STATE}/$w.tries" 2>/dev/null || echo 0); [ "$n" -ge 3 ] && { echo done; exit 0; }; echo $((n + 1)) > "${STATE}/$w.tries"; echo "$w"`;

const Done = Schema.Struct({
  text: Schema.String,
  commit: Schema.String,
  proposals: Schema.Array(Schema.String),
});

const brief = `
週に 1 回の、指示の見直し (workflow) です。この repo (dotfiles) の指示を見直して直します。確認は求めず、最後まで実行してください。
Skill \`organize-config\` を review で使い、その観点と直し方に従います。

## 範囲
agents/ (AGENTS.md と docs)、claude/CLAUDE.md、claude/rules/、claude/skills/ (synced/ は除く)、claude/docs/、t3/workflows/ の中の依頼文とコメント、claude/hooks/ と bin/ の説明のコメント。
最初に範囲のファイルを一覧にし、一覧のすべてを読む (bin/ は説明のコメントだけでよい)。
プログラムの動作は変えない (モデルの版の指定だけは、同じ系統の新しい版に上げてよい。使える版は ~/.t3/caches/claudeAgent.json の models)。文書と実装がずれていたら、実装を正として文書を直す。実装のほうが誤りに見えるときは、直さずに案に挙げる。件数や種類を挙げている文 (「〜は 3 つ」など) は、実装の数と突き合わせる。

## 進め方
1. \`git status\` を見る。自分が入れていない未コミットの変更があるファイルには触れない。
2. 書きすぎを削る。読まれる頻度の高いものから 1 組選び (毎回読み込まれる AGENTS.md・CLAUDE.md・rules/ → skill → 定期実行の依頼文 → 設計文書の順。同じ段では大きいものから。この見直しの commit を git log で見て、最近選んだものは後に回す)、書きすぎの観点だけで通して読み、該当する文を削る。監査が修正前と比べて確かめるので、削りすぎを恐れて残さない。削らないと決めたときは、理由を最後の報告に書く。選んだ文書と、前後の文字数を commit message に書く。
3. ほかの観点で範囲全体を見直して直す。人が差分を読み切れる量 (目安は 300 行) に収め、効果の大きいものから直す。残りは次の週に回す。
4. t3/workflows/ のファイルを直したら、その workflow の version を 1 つ上げる。
5. 人に聞くのは、実装・設計文書・既存の決まりのどれからも答えが出ず、選び方で運用が変わるものだけにする (多くて 3 件)。食い違いのうち、実装か、ほかの複数の文書がどちらかに揃っているものは、そちらに揃えて直し、直したことに含める。
6. agents/docs/dotfiles-privacy.md の確認を通し、自分の変更だけを 1 つの commit にする。push はしない。前の週の見直しの commit が未 push のまま一番上にあれば、それにまとめる。ほかの commit は書き換えない。
7. この thread の最後に、直したことと理由、決めてほしい案 (今の決まり・案・理由) を書く。

最後に {text, commit, proposals} を返す。text は直したことの要約を 1 文、commit は作った commit の短い hash (直すものが無ければ空)、proposals は決めてほしい案を 1 件 1 文 (無ければ空の配列)。人への通知は workflow が出す。
`;

const Audited = Schema.Struct({ ok: Schema.Boolean, commit: Schema.String, reverted: Schema.Array(Schema.String), text: Schema.String });

const auditBrief = (base: string, commit: string) => `
指示の見直し (workflow) で入った直しの監査です。この repo (dotfiles) の commit ${commit} を、直す前の ${base} と比べます。確認は求めず、最後まで実行してください。
Skill \`organize-config\` の「直しの監査」に従います。差分は \`git diff ${base} ${commit}\`、修正前の文書は \`git show ${base}:<path>\`、修正後は \`git show ${commit}:<path>\` で読みます。
差分に別の作業の commit が混ざっていれば、${commit} の変更だけを監査します。

- モデルの版を変えていれば、その版が ~/.t3/caches/claudeAgent.json の models にあるかも確かめる。無ければ戻す。
- 戻すときは該当の部分だけを直し、${commit} が一番上の未 push の commit なら amend、そうでなければ新しい commit にする。t3/workflows/ のファイルを戻したら version を 1 つ上げる。agents/docs/dotfiles-privacy.md の確認を通す。push はしない。
- 新しい直しは足さない。気づいたことは text に書く。
- この thread の最後に、場面ごとの、修正前と修正後の答えの要点と判定を表で書く。

最後に {ok, commit, reverted, text} を返す。ok は、残った直しがすべて合格なら true。commit は最後の状態の短い hash。reverted は戻した箇所と理由を 1 件 1 文 (無ければ空の配列)。text は監査の結果を 1 文 (試した場面の数を含める)。
`;

export const instructions = T3.workflow(
  "確かめる-指示の見直し",
  { version: 5, payload: T3.Tick, triggers: [T3.every("1 hour")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours(10)) return yield* T3.skip("平日 10〜23 時以外は動かさない");
    const project = yield* cli("設定を読む", `python3 -c 'import json,os;print((json.load(open(os.path.expanduser("~/.claude/local.json"))).get("lanes") or {}).get("project",""))'`);
    if (!project) return yield* T3.skip("local.json に lanes.project が無い");
    const week = yield* cli("今週の分が済んでいるか確かめる", BEGIN);
    if (week === "done") return yield* T3.skip("今週の分は済んでいる");
    yield* T3.title(`指示の見直し: ${week} の週`);
    const base = yield* cli("直す前の commit を控える", `git -C "$PROJECT" rev-parse --short HEAD`, { PROJECT: project });
    // 失敗しても一時停止で残さない (残すと、この定義の編集が反映されなくなる)。次の回が試し直す
    const r = yield* T3.agent.try("指示を見直す", { project, title: `指示の見直し (${week} の週)`, model: MODEL.top, brief, returns: Done, timeout: "90 minutes" });
    if (r.outcome !== "done") return `終えられなかった (次の回で試し直す): ${r.reason}`;
    const { text, proposals } = r.value;
    // 監査は、直した agent の思い込みを引き継がないよう、新しい thread と別のモデルで行う
    const a = r.value.commit
      ? yield* T3.agent.try("直しを監査する", { project, title: `指示の見直しの監査 (${week} の週)`, model: MODEL.judge, brief: auditBrief(base, r.value.commit), returns: Audited, timeout: "60 minutes" })
      : undefined;
    const audited = a?.outcome === "done" ? a.value : undefined;
    const commit = audited?.commit || r.value.commit;
    const audit = !a ? "" : !audited ? `監査は終えられなかった: ${a.outcome === "done" ? "" : a.reason}` : `監査${audited.ok ? "合格" : "で問題あり"}: ${audited.text}${audited.reverted.length ? ` 戻した ${audited.reverted.length} 件: ${audited.reverted.join(" / ")}` : ""}`;
    yield* cli("今週の分を済みにする", `touch "${STATE}/$WEEK.done"`, { WEEK: week });
    yield* T3.title(`指示の見直し: ${text.split("\n")[0]}`);
    if (commit || proposals.length) {
      const msg = [commit ? `${text} (commit ${commit}、未 push)。${audit}` : "", proposals.length ? `決めてほしい案 ${proposals.length} 件: ${proposals.join(" / ")}` : ""].filter(Boolean).join("。");
      yield* cli("通知", 'claude-task notify "指示の見直し: 確認待ち" "$MSG" && echo 通知した', { MSG: msg });
    }
    return [text, commit && `commit ${commit}`, audit, ...proposals.map((p) => `案: ${p}`)].filter(Boolean).join("\n");
  }),
);

export default [instructions];
