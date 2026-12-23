// 人に渡す (止まっているタスク): 自動では動かないタスク (分析・依頼・epic、待ちに入ったままのもの) を、平日 10 時以降に 1 日 1 回、1 通にまとめて知らせる
// 何を挙げるかは `claude-task remind` が決める。作業と thread の停止は「確かめる-見張り」が復旧するので、ここでは扱わない
import { cli, headline, workHours } from "./_lib.ts";

export const tasks = T3.workflow(
  "人に渡す-止まっているタスク",
  { version: 1, payload: T3.Tick, triggers: [T3.every("30 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    if (!workHours(10)) return yield* T3.skip("平日 10 時より前と夜は動かさない");
    const out = yield* cli("claude-task remind", "claude-task remind --take");
    if (!out.startsWith("止まっている")) return yield* T3.skip(out);
    yield* T3.title(headline(out));
    // 通知は短く切られるので、優先度の高いものから 3 件だけ載せる。全部は claude-task remind で見る
    const top = out.split("\n").slice(1, 4).map((l) => l.trim()).join(" / ");
    yield* cli("通知する", 'claude-task notify "$TITLE" "$MSG" && echo 通知した', { TITLE: headline(out), MSG: `${top}。一覧: claude-task remind` });
    return out;
  }),
);

export default [tasks];
