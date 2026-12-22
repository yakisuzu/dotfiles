// 確かめる (見張り): 限定解除の間、レーンと定期実行の変化を見張り、手が要るものを見張り役の thread (限定解除を始めた session) に知らせる
// 何を変化とみなすか・届け直しは `claude-task lanes` が決める。判断と継続指示は見張り役がする。限定解除でなければ何もしない
import { cli } from "./_lib.ts";

export const lanes = T3.workflow(
  "確かめる-見張り",
  { version: 1, payload: T3.Tick, triggers: [T3.every("5 minutes")], concurrency: 1 },
  () => Effect.gen(function* () {
    const text = yield* cli("claude-task lanes", "claude-task lanes --notify");
    yield* T3.title(`見張り: ${text.split("\n")[0].slice(0, 80)}`);
    return text;
  }),
);

export default [lanes];
