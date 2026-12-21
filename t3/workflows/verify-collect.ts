// 確かめる (回収): タスクに紐づく ready の PR を見て、残件があれば担当 session に戻し、止まったものは人に通知する
// 残件の数え方・歯止め・届け方は `claude-task collect` が決める。merge 済みのタスクは、下の「確かめる-片付け」を始めて閉じる (workflow は file をまたいで呼べないので同じ file に置く)
import { cli, headline, workHours } from "./_lib.ts";

// 回収: タスクに紐づく ready の PR に残件 (CI の失敗、未解決の review thread) があれば、担当 session に次の方針で対応を頼む
const collectInstructions = `
この依頼はユーザーが事前に承認済みなので、承認を待たずに対応してください。
PR の目的の範囲内で確かめられる指摘と CI の失敗は、直して検証し、1 回の push にまとめ、thread に返信します。
別の自動処理が人に引き渡した項目があれば、引き渡しのコメントを読み、この環境で確かめられるもの (テストの実行など、向こうの環境で検証できなかったもの) を直します。
仕様・設計の判断が要る / PR の目的の外に広がる / 外との契約が変わる / 確かめる手段が無い指摘は、直さずに thread へ理由と決めてほしい点を返信して残します。
force push・merge・draft と ready の切り替えはしません。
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
  : h.reason.includes("回依頼しても") ? "3 回頼んでも残件が消えません。session では直せない可能性があります"
  : h.reason.startsWith("引き渡し済み") ? "対応するタスクがありません。直すならタスクを積みます"
  : h.reason.startsWith("session 終了") ? "repo が見つからず session を起動できません。タスクの dir を確かめます"
  : "repo ごとの点検が、人の確認が要ると判断しました";

// 片付け: タスクの PR がすべて merge 済みになったら、担当 thread に次を頼む
const doneInstructions = (id: string) => `
回収 (workflow) からの依頼です。${id} の PR はすべて merge 済みです。ユーザーが事前に承認済みなので、承認を待たずに片付けてください。
1. worktree 内にいれば ExitWorktree (action: keep) で本体に戻る。
2. 残す結論・知見があれば、先に plan か issue / PR に書く。
3. \`claude-task done ${id} "PR merged"\` を実行する。
4. この thread を対応済みにする (t3_thread_organize)。
やったことを 1〜2 行で返してください。
`;

// 片付け: merge 済みのタスクを done にする。担当 thread があれば thread に頼み、無ければここで done にする
export const cleanup = T3.workflow(
  "確かめる-片付け",
  { version: 1, payload: Schema.Struct({ id: Schema.String, title: Schema.String, thread: Schema.String }), triggers: [] },
  (p) => Effect.gen(function* () {
    yield* T3.title(`片付け: ${p.id} ${p.title}`);
    const said = p.thread
      ? (yield* T3.agent("担当 thread に片付けを頼む", { thread: { threadId: p.thread }, brief: doneInstructions(p.id), returns: Schema.String, timeout: "30 minutes" })).value
      : "担当 thread なし";
    // thread が done まで済ませていなければ、ここで done にする
    const left = yield* cli("done を確かめる", 'claude-task brief "$ID" >/dev/null 2>&1 && claude-task done "$ID" "PR merged" || echo "done 済み"', { ID: p.id });
    return `${said}\n${left}`;
  }),
);

const Item = Schema.Struct({ id: Schema.String, title: Schema.String });
const Report = Schema.Struct({
  text: Schema.String,
  merged: Schema.Array(Schema.Struct({ ...Item.fields, thread: Schema.String })),
  held: Schema.Array(Held),
});

export const collect = T3.workflow(
  "確かめる-回収",
  { version: 1, payload: T3.Tick, triggers: [T3.every("30 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours()) return yield* T3.skip("平日 9〜23 時以外は動かさない");
    const out = yield* cli("claude-task collect", 'claude-task collect --json --instructions "$INSTRUCTIONS"', { INSTRUCTIONS: collectInstructions });
    const r = Schema.decodeUnknownSync(Report)(JSON.parse(out));
    yield* T3.title(`回収: ${headline(r.text)}`);
    // 同じ key の実行は 1 回だけ始まる (片付けはタスクごとに 1 回、要確認は要確認に移るたびに 1 回)
    const begin = (name: string, run: Effect.Effect<unknown, unknown, unknown>) =>
      T3.step(name, { returns: Schema.String, retry: { times: 0 } }, Effect.as(run, "開始"));
    for (const m of r.merged) yield* begin(`片付けを始める: ${m.id}`, T3.start(cleanup, { id: m.id, title: m.title, thread: m.thread }, { key: `done ${m.id}` }));
    for (const h of r.held) {
      const name = `${h.id === "-" ? "タスクなし" : h.id} ${h.title}`;
      yield* cli(`要確認を通知: ${h.id} ${h.ref}`, 'claude-task notify $TASK "回収: 要確認 ($REASON)" "$MSG" "$URL" && echo 通知した', {
        TASK: h.id === "-" ? "" : `--task ${h.id}`, REASON: h.reason, MSG: `${name}。${whatToDo(h)}`, URL: h.url,
      });
    }
    return r.text;
  }),
);

export default [collect, cleanup];
