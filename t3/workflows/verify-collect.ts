// 確かめる (回収): 止まったものを拾う。基準を満たした draft を ready にし、ready の PR の残件と、枠の中 (起動済みで PR が ready になる前) で止まっている作業を担当 session に戻す。タスクの無い自分の PR (止まっている draft と、残件のある ready) は引き取って起動する。戻せないものは人に通知し、残っている間は 1 日 1 回思い出させる
// 残件の数え方・歯止め・届け方は `claude-task collect` が決める。merge 済みのタスクは、下の「確かめる-片付け」を始めて閉じる (workflow は file をまたいで呼べないので同じ file に置く)
import { cli, headline, limitReleased, workHours } from "./_lib.ts";

// 回収: ready の PR に残件 (CI の失敗、未解決の review thread、conflict、評価報告の指摘) があれば、担当 session に次の方針で対応を頼む
const collectInstructions = `
この依頼はユーザーが事前に承認済みなので、承認を待たずに対応してください。
PR の目的の範囲内で確かめられる指摘と CI の失敗は、直して検証し、1 回の push にまとめ、thread に返信します。
別の自動処理が人に引き渡した項目があれば、引き渡しのコメントを読み、この環境で確かめられるもの (テストの実行など、向こうの環境で検証できなかったもの) を直します。
評価報告が無ければ、repo の評価の skill をこの環境で実行して今の head の報告を付けます。報告に important・nit・UT 追加候補が残っていれば、0 件になるまで直して再評価します。CI に評価の workflow が無い repo でも、skill をこの環境で実行すれば PR に報告を付けられます (session で skill が有効でなければ、skill の本文を読んで同じ手順で行う)。実行してみて付けられなかったときだけ、その理由を人に残します。conflict は base branch を merge commit で取り込んで解消します。
仕様・設計の判断が要る / PR の目的の外に広がる / 外との契約が変わる / 確かめる手段が無い指摘は、直さずに thread へ理由と決めてほしい点を返信して残します。
PR は ready のまま直します (draft に戻さない)。force push と PR の merge はしません。
`;

// 枠の中で止まっている作業 (起動済みなのに PR が ready になっていない) の担当 session に、次の方針で続きを頼む。完走に使う skill は CLI が repo ごとに足す
const stalledInstructions = `
この依頼はユーザーが事前に承認済みなので、承認を待たずに進めてください。
ゴールは PR を ready にすることです。上の進め方に従い、直す → 検証 → push → 再評価を、次がすべてそろうまで繰り返してから ready に切り替えます。
- 今の head に対する評価報告で、important・nit・UT 追加候補が 0 件 (評価報告の仕組みが無い repo はセルフレビューの指摘が 0 件)
- CI がすべて成功、conflict なし、未 resolve の thread が 0 件
1 周で終わらず、残っている限り続けます。CI や再評価の結果は待ってから判断します。ブラウザ未実施と検証不能は ready を止めません (PR 本文に残します)。
仕様・設計の判断が要る / タスクの目的の外に広がる / 外との契約が変わる / 確かめる手段が無いときは、進めずに止まって人に残します。
PR の merge と force push はしません。
`;

// 担当 session が 2 日以上動いていなかったときに、先頭に足す
const awayInstructions = `
2 日以上離れているので、まず最新を取り込んでください。作業 branch を pull し (ほかの自動処理や人が push していることがある)、base branch を merge commit で取り込んでから続きに入ります。
conflict は解消します (解消に判断が要るなら止まって人に残す)。rebase と force push はしません。
`;

const Held = Schema.Struct({
  id: Schema.String, title: Schema.String, ref: Schema.String, url: Schema.String,
  reason: Schema.String, residuals: Schema.Array(Schema.String), sent: Schema.Number, human: Schema.String,
});

// 要確認: 回収が自動では進められない PR を、人に通知する。クリックすると担当 session に移る (session が無ければ PR)。
// 通知に添える「人がやること」
const whatToDo = (h: typeof Held.Type) =>
  h.reason.startsWith("人の判断待ち") ? `決めてほしい点: ${h.human || "担当 session の最後の発言を見る"}`
  : h.reason.includes("変化なし") ? "依頼から 1 日たっても PR が動いていません。担当 session が止まっていないか見ます"
  : h.reason.includes("ready にならず") ? "繰り返し頼んでも ready になりません。session を見て、進めるか畳むか決めます"
  : h.reason.includes("回依頼しても") ? "3 回頼んでも残件が消えません。session では直せない可能性があります"
  : h.reason.includes("聞き返し中") ? "担当 session が質問で止まっています。session で答えます"
  : h.reason.startsWith("session 終了") ? "repo が見つからず session を起動できません。タスクの dir を確かめます"
  : "repo ごとの点検が、人の確認が要ると判断しました";

// 片付け: タスクの PR がすべて merge 済みになったら done にし、担当 session に次を伝える (返事は待たない)。
// done にするのは workflow で、session や thread を閉じることとは切り離す (thread は途中で閉じることがあり、閉じても done を意味しない)
const doneNotice = (id: string) => `
回収 (workflow) からの連絡です。${id} の PR がすべて merge 済みなので、タスクを done にしました (branch と worktree の片付けを含む)。
残す結論・知見があれば plan か issue / PR に書いてください。worktree 内にいれば本体に戻ります (ExitWorktree、action: keep)。
ほかに作業は要りません。返事も不要です。
`;

// 片付け: merge 済みのタスクを done にする。担当 session には伝えるだけで、頼まない (届かなくても done は進める)
export const cleanup = T3.workflow(
  "確かめる-片付け",
  { version: 2, payload: Schema.Struct({ id: Schema.String, title: Schema.String, thread: Schema.String }), triggers: [] },
  (p) => Effect.gen(function* () {
    yield* T3.title(`片付け: ${p.id} ${p.title}`);
    // done でタスクが消えると届け先を引けなくなるので、先に伝える (実行中・聞き返し中・届け先なしは見送る)
    const told = yield* cli("担当 session に伝える", 'claude-task brief "$ID" >/dev/null 2>&1 || { echo "done 済み"; exit 0; }; printf %s "$MSG" | claude-task send "$ID" -- - >/dev/null 2>&1 && echo "伝えた" || echo "伝えていない (届け先なし・実行中など)"', { ID: p.id, MSG: doneNotice(p.id) });
    const left = yield* cli("done にする", 'claude-task brief "$ID" >/dev/null 2>&1 && claude-task done "$ID" "PR merged" || echo "done 済み"', { ID: p.id });
    return `${told}\n${left}`;
  }),
);

const Item = Schema.Struct({ id: Schema.String, title: Schema.String });
const Report = Schema.Struct({
  text: Schema.String,
  merged: Schema.Array(Schema.Struct({ ...Item.fields, thread: Schema.String })),
  held: Schema.Array(Held),
  remind: Schema.Array(Held),
  errors: Schema.Array(Schema.Struct({ id: Schema.String, ref: Schema.String, error: Schema.String })),
  errors_changed: Schema.Boolean,
});

export const collect = T3.workflow(
  "確かめる-回収",
  { version: 10, payload: T3.Tick, triggers: [T3.every("30 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours() && !(yield* limitReleased())) return yield* T3.skip("平日 9〜23 時以外は動かさない");
    const out = yield* cli("claude-task collect", 'claude-task collect --json --instructions "$INSTRUCTIONS" --stalled-instructions "$STALLED" --away-instructions "$AWAY"',
      { INSTRUCTIONS: collectInstructions, STALLED: stalledInstructions, AWAY: awayInstructions });
    const r = Schema.decodeUnknownSync(Report)(JSON.parse(out));
    yield* T3.title(`回収: ${headline(r.text)}`);
    // 同じ key の実行は 1 回だけ始まる (片付けはタスクごとに 1 回、要確認は要確認に移るたびに 1 回)
    const begin = (name: string, run: Effect.Effect<unknown, unknown, unknown>) =>
      T3.step(name, { returns: Schema.String, retry: { times: 0 } }, Effect.as(run, "開始"));
    for (const m of r.merged) yield* begin(`片付けを始める: ${m.id}`, T3.start(cleanup, { id: m.id, title: m.title, thread: m.thread }, { key: `done ${m.id}` }));
    // 要確認に移った回と、残ったまま日をまたいだとき (1 日 1 回) に通知する
    const notices = [...r.held.map((h) => ({ h, head: "要確認" })), ...r.remind.map((h) => ({ h, head: "まだ要確認" }))];
    for (const { h, head } of notices) {
      const name = `${h.id === "-" ? "タスクなし" : h.id} ${h.title}`;
      yield* cli(`要確認を通知: ${h.id} ${h.ref}`, 'claude-task notify $TASK "回収: $HEAD ($REASON)" "$MSG" "$URL" && echo 通知した', {
        TASK: h.id === "-" ? "" : `--task ${h.id}`, HEAD: head, REASON: h.reason, MSG: `${name}。${whatToDo(h)}`, URL: h.url,
      });
    }
    // 点検・依頼・起動の失敗は、中身が変わった回だけ通知する (同じエラーが続く間は鳴らさない。一覧は実行の結果に出る)
    if (r.errors_changed) {
      const e = r.errors[0];
      yield* cli("エラーを通知", 'claude-task notify "回収: エラー $N 件" "$MSG" && echo 通知した', { N: String(r.errors.length), MSG: `${e.id} ${e.ref}: ${e.error}` });
    }
    return r.text;
  }),
);

export default [collect, cleanup];
