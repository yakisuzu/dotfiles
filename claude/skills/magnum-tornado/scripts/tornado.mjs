#!/usr/bin/env node
// 分析 → 作業 → 再分析を回す。書き込むのは run だけで、各役は決まった形の結果を返す。
// 状態は <dir> のファイルにあり、run を打ち直せば続きから始まる。
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, execFileSync } from 'node:child_process';

const USAGE = `usage: tornado.mjs <command> <dir>
  init <dir> [--hours <n>] [--parallel <n>] [--per-round <n>] [--max-items <n>] [--no-check] [--cwd <作業場所>]
  run <dir>                  回す (続きからも同じ)。--hours を付けた init なら、時間切れの後は数え直す
  status <dir>
  stop <dir>                 実行中の件を戻して止める`;
const MIN = 60_000;
const SEGMENT = 105 * MIN; // background のコマンドは最長 2 時間なので、手前で区切って打ち直してもらう
const JOB_TIMEOUT = 60 * MIN;
const PROBE_DRY = 2; // 並行の見直しで、必須の基準が続けて増えなければ収束とみなす回数

const die = (m) => { console.error(m); process.exit(2); };
const [cmd, dirArg, ...rest] = process.argv.slice(2);
if (!cmd || !dirArg) die(USAGE);
const dir = path.resolve(dirArg);
const P = (...a) => path.join(dir, ...a);
const read = (f) => JSON.parse(fs.readFileSync(f, 'utf8'));
const write = (f, s) => { fs.writeFileSync(`${f}.tmp`, s); fs.renameSync(`${f}.tmp`, f); };
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
const line = (v) => String(v ?? '').replace(/\s+/g, ' ').trim();

const f = {};
for (let i = 0; i < rest.length; i++) {
  if (!rest[i].startsWith('--')) die(USAGE);
  f[rest[i].slice(2)] = rest[i + 1] === undefined || rest[i + 1].startsWith('--') ? true : rest[++i];
}
const num = (k, d) => {
  if (f[k] === undefined) return d;
  const n = Number(f[k]);
  if (!(n > 0)) die(`--${k} は正の数`);
  return n;
};
const after = (h) => new Date(Date.now() + h * 60 * MIN).toISOString();

const summary = (s) => {
  const v = Object.entries(s.items);
  const ids = (fn) => v.filter(([, i]) => fn(i)).map(([id]) => id);
  return {
    total: v.length, queued: ids((i) => i.status === 'queued').length, running: ids((i) => i.status === 'running'),
    pass: ids((i) => i.verdict === 'pass').length, fail: ids((i) => i.verdict === 'fail').length,
    blocked: ids((i) => i.verdict === 'blocked'), refuted: ids((i) => i.check === 'refuted'), error: ids((i) => i.status === 'error'),
    criteria: Object.fromEntries(s.criteria.map((a) => [a.id, a.result ?? '未監査'])), leftover: s.leftover, disputes: s.disputes,
    rounds: s.round, until: s.until, usage: s.usage,
  };
};

const str = { type: 'string' };
const obj = (properties) => ({ type: 'object', properties, required: Object.keys(properties), additionalProperties: false });
const findings = { type: 'array', items: str, maxItems: 2, description: '後の役が知らないと間違える前提・判断・外した案とその理由だけ。根拠の ID を添えて 1 つ 1 行。findings.md にあることの言い直し・件の結果・作業後の状態は書かない。前の記録が誤りなら訂正を書く。ふつうは空' };
const criterion = obj({
  title: { type: 'string', description: '満たすべきことを 1 行' },
  how: { type: 'string', description: '第三者が実物で判定できる確かめ方 (実行するコマンド、見る場所、比べる相手)' },
  failIf: { type: 'string', description: '不合格になる線' },
});
const added = obj({
  ...criterion.properties,
  scenario: { type: 'string', description: '依頼した人のふつうの使い方の中で、この穴から実際に害が出る場面' },
  level: { type: 'string', enum: ['must', 'nice'], description: 'must は、scenario が現実に起き、放置すると依頼した人が不合格にするもの。まれな入力・念のため・好みは nice' },
});
const addCriteria = { type: 'array', items: added, description: '今の基準をすべて満たしても品質が悪いままになる穴を見つけたときだけ、それを塞ぐ基準。protocol.md の目的と範囲を越える要求は足さない。ふつうは空' };
const SCHEMA = {
  define: obj({ criteria: { type: 'array', items: criterion, minItems: 1 } }),
  probe: obj({
    badExamples: { type: 'array', items: str, description: '今の基準をすべて満たすのに品質が悪い成果物の具体例。作れなければ空' }, addCriteria,
    disputes: { type: 'array', items: str, description: '目的と範囲を越えている、または満たしようがない基準の ID と理由。人に伝えるだけで、基準は変わらない。ふつうは空' },
  }),
  scout: obj({
    options: { type: 'array', items: obj({ title: str, why: { type: 'string', description: '今の進め方より良くなる理由と、その根拠 (調べた場所、試した結果)' }, how: { type: 'string', description: '最初の一手と、うまくいかないと分かる条件' } }) }, findings,
  }),
  analyze: obj({
    goalMet: { type: 'string', description: '目的を達成したと確かめられたときだけ、その根拠。それ以外は空文字' },
    tasks: { type: 'array', items: obj({ title: str, body: str }) }, findings,
  }),
  work: obj({
    verdict: { type: 'string', enum: ['pass', 'fail', 'blocked'] }, summary: { type: 'string', description: '結果を 1 行' },
    report: { type: 'string', description: 'したこと、確かめたこと、確かめていないこと、次にやるとよいこと' }, findings,
  }),
  check: obj({ verdict: { type: 'string', enum: ['confirmed', 'refuted'] }, summary: str, report: str, findings, addCriteria }),
  goal: obj({
    results: { type: 'array', items: obj({ id: str, result: { type: 'string', enum: ['met', 'unmet', 'unverified'] }, evidence: { type: 'string', description: '自分で確かめた内容 (コマンドと出力、見た場所)。伝聞は根拠にしない' } }) },
    summary: str, report: str, findings, addCriteria,
  }),
};

const COMMON = `まず ${P('protocol.md')} (目的・手順・守ること) と ${P('findings.md')} (確定した前提・判断) と ${P('audit.md')} (監査の基準。無ければまだ決まっていない) を全部読む。
人には確認できない。merge・push・削除・外部への送信など元に戻せない操作は、protocol.md に許可が書いてあるものだけ行う。
${dir} の中で書いてよいのは work/ だけ。ビルドした実行ファイルや取得した依存は終わる前に消す。`;

const CRITERIA = `よい基準の条件:
- 作った本人でない者が、実物を見て同じ判定になる。「適切に」「十分に」のような言葉で終わらせず、確かめ方と不合格の線を書く
- 成果物の質そのものを見る。テストが通る・件数がある・文書があるのような、質が悪くても満たせる代わりの指標だけにしない
- 観点の抜けを見る: 依頼の意図に合うか、正しいか (境界と異常も)、対象に漏れが無いか、既存を壊していないか、主張に再現できる根拠があるか、使う人が困らないか。関係ない観点は無理に作らない
- 対象は成果物だけ。報告の書き方、確かめの手順、作業の進め方は基準にしない (根拠の有無は別に確かめている)
- 重なる基準は 1 つにまとめる。protocol.md の目的と範囲を越える要求や、好みの要求は入れない`;

const PROMPT = {
  define: (s) => `あなたは監査の基準を決める役。${COMMON}
作業を始める前に、「これを全部満たせば、依頼した人が見ても完走と認める」基準を決める。対象の現状も調べて、この題材に合わせて具体的に書く。自分では作業しない。
${CRITERIA}
${s.criteria.length ? 'audit.md の基準は protocol.md が変わる前のもの。変わった点に合わせて見直し、残すものも含めて全部を返す。protocol.md の変更と関係ない基準は緩めない。' : ''}`,
  probe: (s, c, { fresh = [] }) => `あなたは監査の基準を疑う役。${COMMON}
${fresh.length ? `作業は進んでいる。実際の結果 (${P('results')} の ${fresh.join(', ')}) と成果物を見て、基準が見落としている質の問題を探す。\n` : ''}audit.md の基準をすべて満たすのに、依頼した人が見たら不合格にする成果物を具体的に考える (手抜き、対象の漏れ、見かけだけの達成、副作用、根拠の無い主張)。作れたら badExamples に書き、それを落とす基準を addCriteria に足す。確かめ方があいまいで判定が割れる基準には、線をはっきりさせた基準を足す。作れなければ両方とも空にする。
${CRITERIA}`,
  scout: (s, c, { fresh }) => `あなたは戦略を調べる役。${COMMON}
${P('LEDGER.md')} と ${P('strategy.md')} (これまでに出た案。無ければ初回) を全部読む。${fresh.length ? `前回の調査の後に終わった件 (${fresh.join(', ')}) の結果も ${P('results')} で読み、今の進め方が効いているかを見る。` : ''}
目的と audit.md の基準に、今より確実に・高い質で届く進め方を、対象の実物や使える資料で調べる。自分では成果物を変えず、試すなら work/ の中だけで行う。
作業と並行して動いているので、件 1 つの直し方ではなく、方針 (順番、分け方、確かめ方、見落としている領域、やめるべき方向) を出す。根拠のある案だけを最大 3 つ返し、既に出た案の言い直しはしない。無ければ空にする。`,
  analyze: (s, c, { fresh, options }) => `あなたは分析役。${COMMON}
続けて ${P('LEDGER.md')} (全件の結果の 1 行要約) を全部読む。古い件の詳細が要れば results/ と items/ を見る。
${fresh.length ? `前回の分析の後に終わった件: ${fresh.join(', ')}。${P('results')} の <ID>.md を全部読み、分かったこと・失敗の原因・残った作業を分析する。` : '前回の分析の後に終わった件は無い。現状を自分で調べる。'}
${options.length ? `${P('strategy.md')} の新しい案 (${options.join(', ')}) を読み、採るかどうかを決めて件に反映する。採らない案は、理由を findings に残す。\n` : ''}自分では作業せず、次に積む件を最大 ${c.perRound} 件返す。調査でも実装などの作業でもよい。積む価値のあるものが無ければ空にする。
- 作業する役は質問できないので、body だけで実行できる全文を書く (何を、どこで、何ができたら完了か)。前の結果を土台にするなら、その ID と使う結論も書く。pass / fail の基準が protocol.md にあれば別の基準を書かない
- 積み済みの件とほぼ同じ件は避ける。同時に動くと衝突する件 (同じファイルを触るなど) と、まだ出ていない結果が要る件は積まない
- 起動だけで固定のトークンを使うので、すぐ終わる小さな件は 1 件にまとめる
- 監査・最終確認・報告の書き直しは積まない (監査役が行う)。成果物を変えるか、次の判断に要る事実を得る件だけを積む
- goalMet は、audit.md の基準を 1 つずつ実物で見て、すべて満たすときだけ書く。満たさない基準があれば、それを満たす件を積む`,
  work: (s, c, { id }) => `あなたは作業する役。${COMMON}
${P('items', `${id}.md`)} の 1 件をやり切る。頼まれた内容は変えない。
判定は protocol.md の基準で行い、件の本文と食い違えば protocol.md を優先する。audit.md のうちこの件に関わる基準も満たす。pass は基準を満たした、fail は満たさなかった、blocked は人の判断・権限が無いと進めない。`,
  check: (s, c, { id }) => `あなたは確かめる役。${COMMON}
${P('items', `${id}.md`)} と、pass とされた結果 ${P('results', `${id}.md`)} を読み、反証するつもりで、相手の手順をなぞらずに自分で確かめる。audit.md のうちこの件に関わる基準も当てはめる。成果物は変えない。成果物に問題があるか、調べた結論が間違っていれば refuted。報告の書き方だけの問題は refuted にせず report に書く。`,
  goal: (s) => `あなたは完走の監査役。${COMMON}
分析役が目的を達成したと判断した。その根拠: ${s.goalMet}
${P('LEDGER.md')} も読み、audit.md の基準 (${s.criteria.map((a) => a.id).join(', ')}) を 1 つも省かず、根拠をなぞらずに今の実物で確かめ、基準ごとに results に返す。確かめられなければ unverified にする。成果物は変えない。足りないものは report に、次に直せるように書く。`,
};

if (cmd === 'init') {
  if (fs.existsSync(P('state.json'))) die('すでにある。続けるなら run');
  for (const d of ['items', 'results', 'work']) fs.mkdirSync(P(d), { recursive: true });
  const parallel = num('parallel', 3);
  write(P('config.json'), `${JSON.stringify({
    cwd: path.resolve(f.cwd ?? '.'), parallel, perRound: num('per-round', parallel), maxItems: num('max-items', null), check: !f['no-check'], scout: true,
    models: { analyze: 'opus', work: 'sonnet', check: 'opus' }, tools: 'Bash,Read,Edit,Write,Glob,Grep', permissionMode: 'auto', extraArgs: [],
  }, null, 2)}\n`);
  write(P('state.json'), JSON.stringify({ hours: num('hours', null), until: null, round: 0, empty: 0, stage: 'define', probes: 0, protocolHash: null, criteria: [], criteriaSeq: 0, baseCriteria: null, leftover: [], disputes: [], options: [], optionsSeen: 0, probedAt: 0, probeDry: 0, scoutedAt: null, seen: 0, finished: [], goalMet: null, items: {}, usage: { agents: 0, tokens: 0, output: 0 } }));
  write(P('findings.md'), '# 確定した前提・判断\n\n');
  write(P('LEDGER.md'), '');
  if (!fs.existsSync(P('protocol.md'))) write(P('protocol.md'), '# 手順\n\n## 目的と、達成とみなす条件\n\n## 分析の仕方と積むもの\n\n## 作業の進め方と、pass / fail の基準\n\n## 守ること (触ってよい範囲、許可する操作)\n');
  console.log(`${P('protocol.md')} と ${P('config.json')} を埋めて run`);
  process.exit(0);
}
if (!fs.existsSync(P('state.json'))) die(`無い: ${dir}`);
const runner = () => { try { const pid = Number(fs.readFileSync(P('run.pid'), 'utf8')); return alive(pid) ? pid : null; } catch { return null; } };
if (cmd === 'status') {
  console.log(JSON.stringify({ active: Boolean(runner()), ...summary(read(P('state.json'))) }));
  process.exit(0);
}
if (cmd === 'stop') {
  const pid = runner();
  if (pid) process.kill(pid, 'SIGTERM');
  console.log(pid ? '止めた' : '動いていない');
  process.exit(0);
}
if (cmd !== 'run') die(USAGE);
if (runner()) die('すでに動いている');

const s = read(P('state.json'));
const c = read(P('config.json'));
write(P('run.pid'), String(process.pid));
const started = Date.now();
const owner = Number(process.env.CLAUDE_PID) || null; // 起動した session
const jobs = new Map(); // job -> { child, kind, id }
let ending = null; // { state, reason }
let failures = 0;

function save() {
  const cell = (v) => line(v).replaceAll('|', '/');
  const rows = Object.entries(s.items).map(([id, i]) => `| ${id} | ${cell(i.title)} | ${i.status} | ${i.verdict ?? ''} | ${i.check ?? ''} | ${cell(i.summary)} |`);
  write(P('LEDGER.md'), ['| ID | 件 | 状態 | 判定 | 確かめ | 要約 |', '|---|---|---|---|---|---|', ...rows, ''].join('\n'));
  if (s.criteria.length) {
    write(P('audit.md'), ['# 監査の基準', '', ...s.criteria.flatMap((a) => [`## ${a.id}: ${a.title}`, '', `- 確かめ方: ${a.how}`, `- 不合格の線: ${a.failIf}`, `- 直近の監査: ${a.result ? `${a.result}。${a.evidence}` : '未監査'}`, `- 決めた job: ${a.by}`, ''])].join('\n'));
  }
  write(P('state.json'), JSON.stringify(s, null, 1));
}
// 基準は足すだけ。途中の役が、通すために緩めることはできない。
// 細かい基準が増え続けて完走しなくなるのを防ぐため、作業を始めてから足せる必須は、始めたときの半分まで。残りは報告に回す
function extend(list, job) {
  const cap = s.baseCriteria ? Math.ceil(s.baseCriteria * 1.5) : Infinity;
  const must = list.filter((a) => a.level !== 'nice').slice(0, Math.max(0, cap - s.criteria.length));
  s.leftover = [...new Set([...s.leftover, ...list.filter((a) => !must.includes(a)).map((a) => line(a.title))])];
  return must.map((a) => {
    const id = `A${++s.criteriaSeq}`;
    s.criteria.push({ id, title: line(a.title), how: line(a.how), failIf: line(a.failIf), by: job });
    return id;
  });
}
const protocolHash = () => crypto.createHash('sha256').update(fs.readFileSync(P('protocol.md'))).digest('hex');
const log = (m) => fs.appendFileSync(P('log.txt'), `${new Date().toISOString()} ${m}\n`);
const end = (state, reason) => { ending ??= { state, reason }; };
const killTree = (pid) => { try { process.kill(-pid, 'SIGTERM'); } catch {} };

// 前の run が後始末できずに落ちたときの残り
for (const i of Object.values(s.items)) {
  if (i.status !== 'running') continue;
  try { if (i.pid && execFileSync('ps', ['-o', 'command=', '-p', String(i.pid)], { encoding: 'utf8' }).includes('claude')) killTree(i.pid); } catch {}
  i.status = i.verdict ? 'check' : 'queued';
}
if (s.hours && !(Date.parse(s.until) > Date.now())) s.until = after(s.hours);
Object.assign(s, { goalMet: null, goalChecked: false, empty: 0 });
save();

function launch(kind, job, ctx) {
  const args = ['-p', '--model', c.models[{ goal: 'check', probe: 'check', define: 'analyze', scout: 'analyze' }[kind] ?? kind], '--strict-mcp-config', '--tools', c.tools, '--permission-mode', c.permissionMode,
    '--output-format', 'json', '--json-schema', JSON.stringify(SCHEMA[kind]), ...c.extraArgs];
  const child = spawn('claude', args, { cwd: c.cwd, detached: true, env: { ...process.env, CLAUDE_SAY_ENABLED: 'false' }, stdio: ['pipe', 'pipe', 'pipe'] });
  let out = '', err = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { err += d; });
  child.stdin.on('error', () => {});
  child.stdin.end(PROMPT[kind](s, c, ctx));
  const timer = setTimeout(() => killTree(child.pid), JOB_TIMEOUT);
  jobs.set(job, { child, kind, ...ctx });
  if (ctx.id) Object.assign(s.items[ctx.id], { status: 'running', pid: child.pid });
  log(`起動 ${job}`);
  child.on('error', (e) => { err += e.message; });
  child.on('close', () => {
    clearTimeout(timer);
    jobs.delete(job);
    let r = null;
    try { r = JSON.parse(out); if (Array.isArray(r)) r = r.at(-1); } catch {}
    if (r?.usage) {
      const u = r.usage;
      s.usage.agents++;
      s.usage.tokens += (u.input_tokens ?? 0) + (u.cache_creation_input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0) + (u.output_tokens ?? 0);
      s.usage.output += u.output_tokens ?? 0;
    }
    if (r && !r.is_error && r.structured_output) {
      failures = 0;
      apply(kind, job, ctx, r.structured_output, r.session_id);
    } else lost(kind, job, ctx, line(r?.result || err || '出力なし').slice(0, 300), r?.api_error_status);
    save();
    step();
  });
}

function apply(kind, job, { id, fresh, options }, r, session) {
  if (r.findings?.length) fs.appendFileSync(P('findings.md'), r.findings.map((x) => `- ${job}: ${line(x)}\n`).join(''));
  log(`完了 ${job} (session ${session}): ${line(r.summary ?? (r.tasks ? `${r.tasks.length} 件` : r.options ? `案 ${r.options.length} 件` : `基準 ${(r.criteria ?? r.addCriteria).length} 件`))}`);
  if (kind === 'define') {
    Object.assign(s, { criteria: [], baseCriteria: null });
    extend(r.criteria, job);
    Object.assign(s, { stage: 'probe', probes: 0, probeDry: 0, goalMet: null, goalChecked: false });
    return;
  }
  if (kind === 'probe') {
    const n = extend(r.addCriteria, job).length;
    s.disputes = [...new Set([...s.disputes, ...r.disputes.map(line)])];
    if (s.stage !== 'probe') { // 作業と並行した見直し
      s.probeDry = n ? 0 : (s.probeDry ?? 0) + 1;
      if (s.probeDry === PROBE_DRY) log('監査の基準は収束した。並行の見直しを終える');
      return;
    }
    // 足した基準もまた疑う。きりが無いので 3 回まで
    if (!n || ++s.probes >= 3) Object.assign(s, { stage: 'ready', baseCriteria: s.criteria.length });
    return;
  }
  if (kind === 'scout') {
    for (const o of r.options) {
      const key = `S${s.options.push(line(o.title))}`;
      fs.appendFileSync(P('strategy.md'), `## ${key}: ${line(o.title)}\n\n- なぜ: ${line(o.why)}\n- 進め方: ${line(o.how)}\n- 出した job: ${job}\n\n`);
    }
    return;
  }
  if (kind === 'analyze') {
    const room = c.maxItems ? c.maxItems - Object.keys(s.items).length : Infinity;
    r.tasks.slice(0, Math.min(c.perRound, room)).forEach((t, n) => {
      const key = `q${job.slice(1)}-${n}`;
      write(P('items', `${key}.md`), `# ${key}: ${line(t.title)}\n\n${t.body}\n`);
      s.items[key] = { title: line(t.title), status: 'queued', attempts: 0 };
    });
    s.seen += fresh.length;
    s.optionsSeen += options.length;
    s.goalMet = line(r.goalMet) || null;
    const waiting = jobs.size > 0 || Object.values(s.items).some((i) => ['queued', 'running', 'check'].includes(i.status));
    s.empty = waiting ? 0 : s.empty + 1;
    return;
  }
  if (kind === 'goal') {
    // 合否は監査役に決めさせず、全部の基準に met と根拠がそろったかで決める
    const got = new Map(r.results.map((x) => [x.id, x]));
    for (const a of s.criteria) {
      const x = got.get(a.id);
      a.result = !x || !line(x.evidence) ? 'unverified' : x.result;
      a.evidence = x ? line(x.evidence) : '監査役が答えなかった';
    }
    const short = s.criteria.filter((a) => a.result !== 'met');
    const added = extend(r.addCriteria, job);
    s.goalChecked = !short.length && !added.length;
    if (s.goalChecked) return;
    // 足りないものを次の分析に読ませて続ける
    write(P('results', `${job}.md`), `# ${job}: 目的の達成は認められない\n\n${line(r.summary)}\n\n${short.map((a) => `- ${a.id} ${a.title}: ${a.result}。${a.evidence}\n`).join('')}${added.length ? `- 基準を足した: ${added.join(', ')} (audit.md)\n` : ''}\n${r.report}\n`);
    s.finished.push(job);
    s.goalMet = null;
    return;
  }
  const i = s.items[id];
  delete i.pid;
  if (kind === 'work') {
    write(P('results', `${id}.md`), `# ${id}: ${i.title}\n\n判定: ${r.verdict}。${line(r.summary)}\n依頼の全文: ../items/${id}.md\n\n${r.report}\n`);
    Object.assign(i, { verdict: r.verdict, summary: line(r.summary), attempts: 0, status: r.verdict === 'pass' && c.check ? 'check' : 'done' });
  } else {
    fs.appendFileSync(P('results', `${id}.md`), `\n## 確かめ: ${r.verdict}\n\n${line(r.summary)}\n\n${r.report}\n`);
    extend(r.addCriteria, job);
    Object.assign(i, { check: r.verdict, summary: `${i.summary} / 確かめ: ${line(r.summary)}`, status: 'done' });
  }
  if (i.status === 'done') s.finished.push(id);
}

function lost(kind, job, { id }, message, status) {
  log(`失敗 ${job}: ${message}`);
  const limit = status === 429 || /hit your .*limit|usage limit/i.test(message);
  if (limit) end('limit', message);
  else if (!ending && ++failures >= 5) end('failing', `5 回続けて失敗: ${message}`);
  if (!id) return;
  const i = s.items[id];
  delete i.pid;
  i.status = kind === 'check' ? 'check' : 'queued';
  if (!limit && !ending && ++i.attempts >= 3) {
    i.status = kind === 'check' ? 'done' : 'error';
    i.summary = line(`${i.summary ?? ''} 3 回失敗: ${message}`);
    s.finished.push(id);
  }
}

function step() {
  if (s.until && Date.now() >= Date.parse(s.until)) end('finished', '時間になった');
  if (Date.now() - started >= SEGMENT) end('continue', '区切り。そのまま run を打ち直す');
  if (!ending) {
    const by = (st) => Object.entries(s.items).filter(([, i]) => i.status === st).map(([id]) => id);
    const working = () => [...jobs.values()].filter((j) => ['work', 'check'].includes(j.kind)).length;
    for (const [st, kind] of [['check', 'check'], ['queued', 'work']]) {
      for (const id of by(st)) if (working() < c.parallel) launch(kind, kind === 'check' ? `c-${id}` : id, { id });
    }
    const full = c.maxItems && Object.keys(s.items).length >= c.maxItems;
    // 目的が変わったら基準を作り直す。それまでの間、新しい分析と完走の判定は待つ
    const setting = [...jobs.values()].some((j) => ['define', 'probe'].includes(j.kind));
    if (c.check && !setting) {
      const h = protocolHash();
      if (h !== s.protocolHash) Object.assign(s, { protocolHash: h, stage: 'define' });
      if (s.stage !== 'ready') launch(s.stage, `${s.stage}${++s.round}`, {});
    }
    const ready = !c.check || s.stage === 'ready';
    const audit = s.goalMet && c.check && !s.goalChecked;
    const why = audit ? null : s.goalMet ? `目的を達成${c.check ? ' (監査済み)' : ''}: ${s.goalMet}` : s.empty >= 3 ? '分析役が 3 回続けて何も積まなかった' : full ? '件数の上限まで終えた' : null;
    const analyzing = [...jobs.values()].some((j) => j.kind === 'analyze');
    const fresh = s.finished.slice(s.seen);
    const options = s.options.slice(s.optionsSeen).map((_, n) => `S${s.optionsSeen + n + 1}`);
    // 作業と並行して、戦略を調べ、基準を見直す。空回りしないよう、終わった件が前回の倍になるごとに 1 回
    if (!why && !audit) {
      const lane = (kind, key) => {
        if ([...jobs.values()].some((j) => j.kind === kind)) return;
        if (s[key] !== null && s.finished.length < Math.max(c.parallel, s[key] * 2)) return;
        const news = s.finished.slice(s[key] ?? 0);
        s[key] = s.finished.length;
        launch(kind, `${kind}${++s.round}`, { fresh: news });
      };
      if (c.scout) lane('scout', 'scoutedAt');
      if (c.check && s.stage === 'ready' && (s.probeDry ?? 0) < PROBE_DRY) lane('probe', 'probedAt');
    }
    // 分析は、手が空きそうで、かつ読む結果が増えたか、動いている作業が無いときに起こす
    if (ready && audit && !jobs.size) launch('goal', `g${s.round}`, {});
    if (ready && !why && !audit && !analyzing && by('queued').length < c.parallel && (fresh.length || options.length || !working())) launch('analyze', `r${++s.round}`, { fresh, options });
    if (why && !jobs.size) end('finished', why);
    save();
  }
  if (ending && !jobs.size) finish();
}

function finish() {
  save();
  fs.rmSync(P('run.pid'), { force: true });
  log(`終了 ${ending.state}: ${ending.reason}`);
  console.log(JSON.stringify({ ...ending, ...summary(s), ledger: P('LEDGER.md') }));
  process.exit(0);
}

function abort(state, reason) {
  ending = { state, reason };
  for (const j of jobs.values()) killTree(j.child.pid);
  for (const i of Object.values(s.items)) if (i.status === 'running') { i.status = i.verdict ? 'check' : 'queued'; delete i.pid; }
  finish();
}
for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, () => abort('stopped', '停止の指示'));
setInterval(() => {
  if (owner && !alive(owner)) abort('stopped', '起動した session が終わった');
  else if (Date.now() - started > SEGMENT + 12 * MIN) abort('continue', '区切りまでに終わらない件を戻した。そのまま run を打ち直す');
  else step();
}, 5000);
step();
