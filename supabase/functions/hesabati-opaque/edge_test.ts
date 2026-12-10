// اختبار تكامل حقيقي لدالة OPAQUE: Deno + HTTP + Postgres + wasm الحقيقي.
// بيئة معزولة فقط — لا Supabase إنتاجي.
//
// الإثباتات المطلوبة:
//  1) تسجيل في نسخة Edge أولى ⇒ دخول من نسخة ثانية.
//  2) إعادة تشغيل الخادم لا تُفقد الحسابات.
//  3) المفتاح نفسه يُشتق دائماً من السرّ ولا يتغير.
//  4) السجل يُسترجع من Postgres فعلاً.
//  5) لا يستطيع مستخدم الوصول إلى حساب آخر.
//
// التشغيل: deno test -A supabase/functions/hesabati-opaque/edge_test.ts

import { buildHandler, EXPECTED_WASM_SHA256 } from "./index.ts";
import { OpaqueCore } from "./wasm.ts";

const DB = Deno.env.get("DATABASE_URL");
const WASM = new URL("./opaque_core.wasm", import.meta.url);
if (!DB) throw new Error("DATABASE_URL required");
if (!(await Deno.stat(WASM).then(() => true).catch(() => false))) {
  throw new Error("opaque_core.wasm missing — build it first");
}

const SETUP_SECRET = new Uint8Array(32).map((_, i) => (i * 7 + 13) & 0xff);
const PEPPER = "test-pepper-0123456789abcdef";

let pass = 0, fail = 0;
function ok(name: string, cond: boolean, extra = "") {
  if (cond) { pass++; console.log(`PASS  ${name}${extra ? "  — " + extra : ""}`); }
  else { fail++; console.log(`FAIL  ${name}${extra ? "  — " + extra : ""}`); }
}

const client = await OpaqueCore.load(WASM);

type App = Awaited<ReturnType<typeof buildHandler>>;
const servers: Deno.HttpServer[] = [];
let apps: App[] = [];

/** نسخة Edge جديدة: نسخة wasm جديدة + اتصالات قاعدة جديدة + منفذ جديد. */
async function startIsolate(opts: { diag?: string } = {}): Promise<{ app: App; url: string }> {
  const app = await buildHandler({
    wasmPath: WASM,
    databaseUrl: DB!,
    setupSecret: SETUP_SECRET,
    pepper: PEPPER,
    expectedWasmSha256: EXPECTED_WASM_SHA256, // يفشل الإقلاع لو كانت البايتات غير المختبَرة
    diagnosticToken: opts.diag,
  });
  const server = Deno.serve({ port: 0, onListen: () => {} }, (req) => app.fetch(req));
  servers.push(server);
  apps.push(app);
  const addr = server.addr as Deno.NetAddr;
  return { app, url: `http://127.0.0.1:${addr.port}` };
}

async function stopAll() {
  for (const s of servers.splice(0)) {
    try { await s.shutdown(); } catch { /* ignore */ }
  }
  for (const a of apps.splice(0)) {
    try { await a.close(); } catch { /* ignore */ }
  }
}

let ipCounter = 0;
const nextIp = () => `10.0.0.${++ipCounter}`;

async function post(url: string, path: string, body: unknown, ip?: string) {
  const res = await fetch(`${url}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-forwarded-for": ip ?? nextIp() },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  let json: Record<string, unknown> = {};
  try { json = JSON.parse(text) as Record<string, unknown>; } catch { /* keep raw */ }
  return { status: res.status, json, text };
}

function regStart(pwd: string) {
  const r = client.raw({ op: "c_reg_start", pwd });
  return { state: String(r.state ?? ""), ke1: r.msg ?? [] };
}
function regFinish(state: string, pwd: string, ke2: number[]) {
  const r = client.raw({ op: "c_reg_finish", state, pwd, msg: ke2 });
  return r.msg ?? [];
}
function loginStart(pwd: string) {
  const r = client.raw({ op: "c_login_start", pwd });
  return { state: String(r.state ?? ""), ke1: r.msg ?? [] };
}
function loginFinish(state: string, pwd: string, ke2: number[]): number[] | null {
  const r = client.raw({ op: "c_login_finish", state, pwd, msg: ke2 });
  return r.ok ? (r.msg ?? []) : null;
}

async function register(url: string, user: string, pwd: string) {
  const s = regStart(pwd);
  const a = await post(url, "/register/start", { user, ke1: s.ke1 });
  if (a.status !== 200) return { ok: false, step: "start", res: a };
  const upload = regFinish(s.state, pwd, a.json.msg as number[]);
  const b = await post(url, "/register/finish", { user, upload });
  return { ok: b.status === 200, step: "finish", res: b };
}

async function login(url: string, user: string, pwd: string) {
  const s = loginStart(pwd);
  const a = await post(url, "/login/start", { user, ke1: s.ke1 });
  if (a.status !== 200) return { ok: false, step: "start", res: a, flow: "" };
  const ke3 = loginFinish(s.state, pwd, a.json.msg as number[]);
  if (!ke3) return { ok: false, step: "client", res: a, flow: "" };
  const flow = String(a.json.flow ?? "");
  const b = await post(url, "/login/finish", { flow, ke3 });
  return { ok: b.status === 200, step: "finish", res: b, flow };
}

async function sql(query: string) {
  const { createSql } = await import("./store.ts");
  const s = createSql(DB!);
  try { return await s.unsafe(query); } finally { await s.end({ timeout: 5 }); }
}

// ---------------------------------------------------------------------------
const isolateA = await startIsolate();
const isolateB = await startIsolate();

const USER1 = "ahmed@example.test";
const USER2 = "sara@example.test";
const PWD1 = "Hesabati2027x";
const PWD2 = "Hesabati2027q";

const reg = await register(isolateA.url, USER1, PWD1);
ok("1a) التسجيل على النسخة أ ينجح", reg.ok, `status=${reg.res.status}`);

const rows = await sql("select record from hesabati_opaque_verifiers");
ok("1b) السجل مخزَّن في Postgres", rows.length === 1 && String(rows[0].record).length > 32);

const crossLogin = await login(isolateB.url, USER1, PWD1);
ok("1c) الدخول من النسخة ب بعد التسجيل في أ", crossLogin.ok,
  `status=${crossLogin.res.status} step=${crossLogin.step}`);

if (!crossLogin.ok) {
  // تشخيص: أي طبقة رفضت؟ (نسخة أ مقابل نسخة ب)
  const probeS = loginStart(PWD1);
  const seed = Array.from(new Uint8Array(32).map((_, i) => i + 1));
  const onA = await isolateA.app.wasm.loginStartSeeded(USER1, probeS.ke1, seed);
  const onB = await isolateB.app.wasm.loginStartSeeded(USER1, probeS.ke1, seed);
  console.log(`probe: sameIsolateOk=${onA.ok} otherIsolateOk=${onB.ok}`);

  // تشخيص كامل داخل نسخة واحدة: هل المشكلة في الحتمية أم في المخزن؟
  const s2 = loginStart(PWD1);
  const started = await isolateA.app.wasm.loginStartSeeded(USER1, s2.ke1, seed.slice());
  console.log(`probe wasmStart=${started.ok} ke2len=${started.msg?.length ?? 0}`);
  if (started.ok && started.msg) {
    const ke3 = loginFinish(s2.state, PWD1, started.msg);
    console.log(`probe clientKe3=${ke3?.length ?? 0}`);
    if (ke3) {
      const rawFin = isolateA.app.core.raw({
        op: "s_login_finish_seeded",
        user: (await isolateA.app.sql`select user_key from hesabati_opaque_verifiers limit 1`)[0].user_key,
        blob: s2.ke1,
        msg: ke3,
        seed,
      });
      console.log(`probe rawFinish=${rawFin.ok} err=${rawFin.errText ?? ""}`);
    }
  }
  const vrows = await isolateB.app.sql`select user_key, length(record) as n from hesabati_opaque_verifiers`;
  const frows = await isolateB.app.sql`select user_key, length(ke1) as k, length(seed) as sd, used_at, exp > now() as live from hesabati_opaque_flows`;
  console.log(`probe verifiers=${JSON.stringify(vrows)}`);
  console.log(`probe flows=${JSON.stringify(frows)}`);
  console.log(`probe crossLoginFlow=${crossLogin.flow} finishStatus=${crossLogin.res.status}`);
}

// إعادة تشغيل كاملة: نسخ جديدة تماماً + اتصالات جديدة
await stopAll();
const isolateC = await startIsolate();
const afterRestart = await login(isolateC.url, USER1, PWD1);
ok("2) إعادة التشغيل لا تُفقد الحساب", afterRestart.ok, `status=${afterRestart.res.status}`);

// نفس المفتاح: تسجيل دخول ثانٍ من نسخة أخرى يعمل بلا أي تغيير
const isolateD = await startIsolate();
const second = await login(isolateD.url, USER1, PWD1);
ok("3) المفتاح ثابت — دخول متكرر من نسخة رابعة", second.ok);

const freshA = await startIsolate();
const freshB = await startIsolate();
const wrong = await login(freshB.url, USER1, "Hesabati2027Z");
// كلمة مرور خاطئة: إما يفشل العميل محلياً (لا يُنتج KE3)، أو يرفض الخادم 401.
ok("4a) كلمة مرور خاطئة لا تنجح أبداً", !wrong.ok, `step=${wrong.step}`);
if (wrong.step === "finish") {
  ok("4a2) رفض الخادم صريح (401)", wrong.res.status === 401, `status=${wrong.res.status}`);
}

const reuse = await post(freshB.url, "/login/finish", { flow: crossLogin.flow, ke3: [1, 2, 3] });
ok("4b) إعادة استخدام التدفق تُرفض (409)", reuse.status === 409, `status=${reuse.status}`);

const unknown = await post(freshB.url, "/login/start", { user: "ghost@example.test", ke1: [1, 2, 3] });
ok("5a) مستخدم غير موجود: نفس الاستجابة العامة (401)", unknown.status === 401);
ok("5b) نص الاستجابة لا يكشف وجود الحساب",
  unknown.text === JSON.stringify({ error: "invalid_request" }) ||
  unknown.text === JSON.stringify({ error: "rate_limited" }));

const reg2 = await register(freshA.url, USER2, PWD2);
ok("6a) حساب ثانٍ مستقل يُسجَّل", reg2.ok);
const user2Login = await login(freshB.url, USER2, PWD2);
ok("6b) الحساب الثاني يدخل بكلمته", user2Login.ok);
const crossPwd = await login(freshB.url, USER2, PWD1);
ok("6c) كلمة مرور حساب آخر لا تعمل (عزل)", !crossPwd.ok);

const count = await sql("select count(*)::int as n from hesabati_opaque_verifiers");
ok("6d) سجلان منفصلان في القاعدة", Number(count[0].n) === 2);

// 8) تزامن حقيقي: طلبان متوازيان على التدفق نفسه
{
  const s = loginStart(PWD1);
  const started = await post(freshB.url, "/login/start", { user: USER1, ke1: s.ke1 }, "198.51.100.7");
  const ke3 = loginFinish(s.state, PWD1, (started.json.msg ?? []) as number[]);
  const flow = String(started.json.flow ?? "");
  if (started.status !== 200 || !ke3 || !flow) {
    ok("8) تزامن: بدء الدخول", false, `status=${started.status}`);
  } else {
    const [r1, r2] = await Promise.all([
      post(freshB.url, "/login/finish", { flow, ke3 }, "198.51.100.7"),
      post(freshB.url, "/login/finish", { flow, ke3 }, "198.51.100.7"),
    ]);
    const wins = [r1, r2].filter((r) => r.status === 200).length;
    const lost = [r1, r2].filter((r) => r.status === 409).length;
    ok("8a) التزامن: واحد فقط ينجح", wins === 1, `wins=${wins} statuses=${r1.status},${r2.status}`);
    ok("8b) التزامن: الآخر يحصل على 409", lost === 1, `lost=${lost}`);
    const after = await post(freshB.url, "/login/finish", { flow, ke3 }, "198.51.100.7");
    ok("8c) التدفق ميت بعد التزامن (لا استهلاك ثانٍ)", after.status === 409, `status=${after.status}`);
  }
}

// حدود المعدّل
let saw429 = false;
for (let i = 0; i < 30 && !saw429; i++) {
  // نفس IP ونفس الحساب: الحدّ يجب أن يعمل
  const r = await post(freshB.url, "/login/start", { user: USER1, ke1: [1, 2, 3] }, "203.0.113.9");
  if (r.status === 429) saw429 = true;
}
ok("7) حدّ المعدّل يعمل (429)", saw429);

// لا أسرار في الاستجابات
const sample = JSON.stringify([
  reg.res.json, crossLogin.res.json, unknown.json, second.res.json,
]);
const secretB64 = btoa(String.fromCharCode(...SETUP_SECRET));
ok("8a) السرّ غير موجود في أي استجابة", !sample.includes(secretB64));
ok("8b) السجل الخادمي غير مُسرَّب", !sample.includes(String(rows[0].record).slice(0, 24)));

// ── 9) فحص WASM الحقيقي وبوابة التشخيص ────────────────────────────────────
{
  const DIAG = "edge-test-diag-token-0123456789abcdef";
  const withDiag = await startIsolate({ diag: DIAG });
  const noDiag = await startIsolate(); // بلا OPAQUE_DIAGNOSTIC_TOKEN

  const noHeader = await fetch(`${withDiag.url}/selftest`);
  ok("9a) /selftest بلا سرّ ⇒ 401", noHeader.status === 401, `status=${noHeader.status}`);

  const wrongTok = await fetch(`${withDiag.url}/selftest`, { headers: { "x-diag-token": DIAG + "x" } });
  ok("9b) /selftest بسرّ خاطئ ⇒ 401", wrongTok.status === 401, `status=${wrongTok.status}`);

  const unset = await fetch(`${noDiag.url}/selftest`, { headers: { "x-diag-token": DIAG } });
  ok("9c) غير مُهيّأ ⇒ 404 كأن المسار غير موجود", unset.status === 404, `status=${unset.status}`);

  const good = await fetch(`${withDiag.url}/selftest`, { headers: { "x-diag-token": DIAG } });
  const body = await good.json() as Record<string, any>;
  const steps = (body.steps ?? {}) as Record<string, { ok?: boolean }>;
  const need = [
    "c_reg_start", "s_reg_start", "c_reg_finish", "s_reg_finish",
    "s_record_export", "s_record_import",
    "c_login_start", "s_login_start", "c_login_finish", "s_login_finish",
    "invalid_input_rejected",
  ];
  const allOps = need.every((k) => steps[k]?.ok === true);
  ok("9d) /selftest ⇒ 200 وكل عمليات WASM نُفِّذت", good.status === 200 && body.ok === true && allOps,
    `status=${good.status} failed_step=${body.step ?? "-"}`);
  ok("9e) export_key مشتق = 64 بايت", body.export_bytes === 64, `bytes=${body.export_bytes}`);
  ok("9f) السجل الخادمي 192 بايت", body.record_bytes === 192, `bytes=${body.record_bytes}`);
  ok("9g) الاستجابة لا تحوي سرّ التشخيص", !JSON.stringify(body).includes(DIAG));
  ok("9h) البصمة المُعلنة تطابق المختبَرة", body.sha256 === EXPECTED_WASM_SHA256);

  // تعطيل/غياب السرّ لا يمسّ /health ولا مسار الدخول
  const hDiag = await fetch(`${withDiag.url}/health`);
  const hPlain = await fetch(`${noDiag.url}/health`);
  ok("9i) /health يعمل في الحالتين", hDiag.status === 200 && hPlain.status === 200,
    `${hDiag.status}/${hPlain.status}`);

  const loginStill = await login(noDiag.url, USER2, PWD2);
  ok("9j) الدخول يعمل بلا سرّ تشخيص", loginStill.ok, `status=${loginStill.res.status}`);
}

await stopAll();
console.log(`\n${fail === 0 ? "ALL PASSED" : "FAILURES"}: ${pass} passed, ${fail} failed`);
if (fail > 0) Deno.exit(1);
