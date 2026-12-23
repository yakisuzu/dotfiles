// 確かめる (指示の見直し): 週に 1 回、この repo の指示を最上位のモデルで見直す。意味の変わらない直しは commit まで行い、push と、決まりの意味が変わる案は人に渡す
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
プログラムの動作は変えない。文書と実装がずれていたら、実装を正として文書を直す。実装のほうが誤りに見えるときは、直さずに案に挙げる。件数や種類を挙げている文 (「〜は 3 つ」など) は、実装の数と突き合わせる。

## 進め方
1. \`git status\` を見る。自分が入れていない未コミットの変更があるファイルには触れない。
2. 見直して直す。人が差分を読み切れる量 (目安は 300 行) に収め、効果の大きいものから直す。残りは次の週に回す。
3. t3/workflows/ のファイルを直したら、その workflow の version を 1 つ上げる。
4. 人に聞くのは、実装・設計文書・既存の決まりのどれからも答えが出ず、選び方で運用が変わるものだけにする (多くて 3 件)。食い違いのうち、実装か、ほかの複数の文書がどちらかに揃っているものは、そちらに揃えて直し、直したことに含める。
5. agents/docs/dotfiles-privacy.md の確認を通し、自分の変更だけを 1 つの commit にする。push はしない。前の週の見直しの commit が未 push のまま一番上にあれば、それにまとめる。ほかの commit は書き換えない。
6. この thread の最後に、直したことと理由、決めてほしい案 (今の決まり・案・理由) を書く。

最後に {text, commit, proposals} を返す。text は直したことの要約を 1 文、commit は作った commit の短い hash (直すものが無ければ空)、proposals は決めてほしい案を 1 件 1 文 (無ければ空の配列)。人への通知は workflow が出す。
`;

export const instructions = T3.workflow(
  "確かめる-指示の見直し",
  { version: 2, payload: T3.Tick, triggers: [T3.every("1 hour")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours(10)) return yield* T3.skip("平日 10〜23 時以外は動かさない");
    const project = yield* cli("設定を読む", `python3 -c 'import json,os;print((json.load(open(os.path.expanduser("~/.claude/local.json"))).get("lanes") or {}).get("project",""))'`);
    if (!project) return yield* T3.skip("local.json に lanes.project が無い");
    const week = yield* cli("今週の分が済んでいるか確かめる", BEGIN);
    if (week === "done") return yield* T3.skip("今週の分は済んでいる");
    yield* T3.title(`指示の見直し: ${week} の週`);
    // 失敗しても一時停止で残さない (残すと、この定義の編集が反映されなくなる)。次の回が試し直す
    const r = yield* T3.agent.try("指示を見直す", { project, title: `指示の見直し (${week} の週)`, model: MODEL.top, brief, returns: Done, timeout: "90 minutes" });
    if (r.outcome !== "done") return `終えられなかった (次の回で試し直す): ${r.reason}`;
    yield* cli("今週の分を済みにする", `touch "${STATE}/$WEEK.done"`, { WEEK: week });
    const { text, commit, proposals } = r.value;
    yield* T3.title(`指示の見直し: ${text.split("\n")[0]}`);
    if (commit || proposals.length) {
      const msg = [commit ? `${text} (commit ${commit}、未 push)` : "", proposals.length ? `決めてほしい案 ${proposals.length} 件: ${proposals.join(" / ")}` : ""].filter(Boolean).join("。");
      yield* cli("通知", 'claude-task notify "指示の見直し: 確認待ち" "$MSG" && echo 通知した', { MSG: msg });
    }
    return [text, commit && `commit ${commit}`, ...proposals.map((p) => `案: ${p}`)].filter(Boolean).join("\n");
  }),
);

export default [instructions];
