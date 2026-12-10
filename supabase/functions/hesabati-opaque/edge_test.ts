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

async function postAuthed(
  url: string,
  path: string,
  body: unknown,
  headers: Record<string, string>,
) {
  const res = await fetch(`${url}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  let json: Record<string, unknown> = {};
  try { json = JSON.parse(text) as Record<string, unknown>; } catch { /* raw */ }
  return { status: res.status, json, text };
}

function sameBytes(a?: number[], b?: number[]): boolean {
  if (!a || !b) return false;
  return a.length === b.length && a.every((x, i) => x === b[i]);
}

async function sha256hex(v: string): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(v)));
  return Array.from(d, (b) => b.toString(16).padStart(2, "0")).join("");
}

// ---------------------------------------------------------------------------
const isolateA = await startIsolate();
const isolateB = await startIsolate();

const USER1 = "ahmed@example.test";
const USER2 = "sara@example.test";
const USER3 = "mk.user@example.test";
const USER4 = "mk.other@example.test";
const USER5 = "sess.user@example.test";
const USER6 = "wrap.user@example.test";
const PWD3 = "Hesabati2027mk";
const PWD5 = "Hesabati2027sess";
const PWD6 = "Hesabati2027wrap";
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

// ── 10) مسار MK: تسجيل على جهاز أول ⇒ فك الغلاف على جهاز ثانٍ ─────────────
{
  const devA = await OpaqueCore.load(WASM);
  const devB = await OpaqueCore.load(WASM); // تثبيت ثانٍ مستقل تماماً
  const OTHER = USER4;
  const mk = Array.from({ length: 32 }, (_, i) => (i * 13 + 7) & 0xff);

  const c1 = devA.raw({ op: "c_reg_start", pwd: PWD3 });
  const s1 = await post(freshB.url, "/register/start", { user: USER3, ke1: c1.msg });
  const c2 = devA.raw({ op: "c_reg_finish", state: c1.state, pwd: PWD3, msg: s1.json.msg });
  const s2 = await post(freshB.url, "/register/finish", { user: USER3, upload: c2.msg });
  ok("10a) التسجيل يعيد export_key (64 بايت)", s2.status === 200 && c2.export?.length === 64,
    `status=${s2.status} export=${c2.export?.length ?? "undefined"}`);

  const wrapped = devA.raw({ op: "wrap", key: c2.export, mk });
  ok("10b) غلاف MK أُنشئ على الجهاز الأول",
    wrapped.ok === true && (wrapped.blob?.length ?? 0) > 44, `blob=${wrapped.blob?.length ?? 0}`);

  const l1 = devB.raw({ op: "c_login_start", pwd: PWD3 });
  const ls = await post(freshB.url, "/login/start", { user: USER3, ke1: l1.msg });
  const l2 = devB.raw({ op: "c_login_finish", state: l1.state, pwd: PWD3, msg: ls.json.msg });
  ok("10c) التثبيت الثاني حصل على export_key", l2.export?.length === 64, `export=${l2.export?.length ?? 0}`);
  ok("10d) مفتاح التغليف نفسه في الجهازين", sameBytes(c2.export, l2.export));

  const opened = devB.raw({ op: "unwrap", key: l2.export, blob: wrapped.blob, mk });
  ok("10e) MK استُعيد على الجهاز الثاني", opened.ok === true && sameBytes(opened.mk, mk));

  // مستخدم آخر: مفتاحه مختلف ⇒ لا يفتح غلاف غيره
  const c3 = devA.raw({ op: "c_reg_start", pwd: PWD3 + "other" });
  const s3 = await post(freshB.url, "/register/start", { user: OTHER, ke1: c3.msg });
  const c4 = devA.raw({ op: "c_reg_finish", state: c3.state, pwd: PWD3 + "other", msg: s3.json.msg });
  await post(freshB.url, "/register/finish", { user: OTHER, upload: c4.msg });
  const cross = devA.raw({ op: "unwrap", key: c4.export, blob: wrapped.blob, mk });
  ok("10f) مستخدم آخر لا يفتح الغلاف", cross.ok === false);

  // كلمة مرور خاطئة: لا export_key ⇒ لا مفتاح تغليف
  const w1 = devB.raw({ op: "c_login_start", pwd: PWD3 });
  const ws = await post(freshB.url, "/login/start", { user: USER3, ke1: w1.msg });
  const w2 = devB.raw({ op: "c_login_finish", state: w1.state, pwd: crypto.randomUUID(), msg: ws.json.msg });
  ok("10g) كلمة مرور خاطئة ⇒ بلا export_key", w2.ok === false && (w2.export?.length ?? 0) === 0);
}

// ── 11) جلسات ما بعد OPAQUE + حدود لا تُتجاوَز بتدوير الترويسة ─────────────
{
  await register(freshB.url, USER5, PWD5); // مستخدم مخصّص لهذا الاختبار (نظيف من الحدّ)
  const a = await login(freshB.url, USER5, PWD5);
  const b = await login(freshB.url, USER5, PWD5); // جهاز ثانٍ
  const t1 = String((a.res.json as any)?.session?.token ?? "");
  const t2 = String((b.res.json as any)?.session?.token ?? "");
  ok("11a) الدخول يصدر رمز جلسة (256-bit)", t1.length >= 32 && t2.length >= 32,
    `len=${t1.length}/${t2.length} st=${a.res.status}/${b.res.status}`);
  ok("11b) رمزان مختلفان لأجهزة متعددة", t1 !== t2 && t1.length > 0);

  const c1 = await post(freshB.url, "/session/check", { token: t1 });
  const c2 = await post(freshB.url, "/session/check", { token: t2 });
  ok("11c) الجلستان صالحتان معاً", c1.status === 200 && c2.status === 200, `${c1.status}/${c2.status}`);

  const tampered = t1.slice(0, -1) + (t1.endsWith("A") ? "B" : "A");
  const bad = await post(freshB.url, "/session/check", { token: tampered });
  ok("11d) رمز معدّل ⇒ 401", bad.status === 401, `status=${bad.status}`);

  const unknown = await post(freshB.url, "/session/check", { token: "x".repeat(43) });
  ok("11e) رمز مجهول ⇒ 401", unknown.status === 401, `status=${unknown.status}`);

  const rev = await post(freshB.url, "/session/revoke", { token: t1 });
  const after1 = await post(freshB.url, "/session/check", { token: t1 });
  const after2 = await post(freshB.url, "/session/check", { token: t2 });
  ok("11f) الإلغاء يبطل جلسة واحدة فقط",
    rev.status === 200 && after1.status === 401 && after2.status === 200, `${after1.status}/${after2.status}`);

  const expTok = "expired." + crypto.randomUUID();
  await sql(`insert into hesabati_opaque_sessions (token_hash, user_key, exp) values ('${await sha256hex(expTok)}', 'k', now() - interval '1 hour')`);
  const exp = await post(freshB.url, "/session/check", { token: expTok });
  ok("11g) جلسة منتهية ⇒ 401", exp.status === 401, `status=${exp.status}`);

  const cols = await sql(`select column_name from information_schema.columns where table_name = 'hesabati_opaque_sessions'`) as unknown as Array<{ column_name: string }>;
  const banned = ["export_key", "export", "mk", "master_key", "password", "secret"];
  ok("11h) جدول الجلسات بلا أي مفتاح أو سرّ",
    !cols.some((c) => banned.includes(c.column_name.toLowerCase())),
    cols.map((c) => c.column_name).join(","));

  // تدوير x-forwarded-for في كل طلب: الحدّ الحسابي يتجاهله تماماً
  let seen429 = false;
  for (let i = 0; i < 12 && !seen429; i++) {
    const r = await post(freshB.url, "/login/start", { user: "rotate@hesabati.invalid", ke1: [1] }, `10.0.0.${i}`);
    if (r.status === 429) seen429 = true;
  }
  ok("11i) تدوير x-forwarded-for لا يتجاوز حدّ الحساب", seen429);
}

// ── 12) أغلفة MK عبر الجلسة: الخادم يخزّن بايتات مغلقة فقط ────────────────
{
  const reg = await register(freshB.url, USER6, PWD6);
  const token = String((reg.res.json as any)?.session?.token ?? "");
  ok("12a) التسجيل يصدر جلسة (للسماح برفع الغلاف قبل أول دخول)", token.length >= 32, `len=${token.length}`);

  const blob = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(76))));

  const noAuth = await postAuthed(freshB.url, "/wrap/put", { blob }, {});
  ok("12b) رفع غلاف بلا جلسة ⇒ 401", noAuth.status === 401, `status=${noAuth.status}`);

  const tiny = await postAuthed(freshB.url, "/wrap/put", { blob: "AAAA" }, { "x-session-token": token });
  ok("12c) غلاف أصغر من الحدّ ⇒ 400", tiny.status === 400, `status=${tiny.status}`);

  const put = await postAuthed(freshB.url, "/wrap/put", { blob }, { "x-session-token": token });
  ok("12d) رفع الغلاف بجلسة صالحة ⇒ 200", put.status === 200, `status=${put.status}`);

  const got = await postAuthed(freshB.url, "/wrap/get", {}, { "x-session-token": token });
  ok("12e) إرجاع الغلاف كما هو حرفياً", got.status === 200 && (got.json as any).blob === blob);

  // مستخدم آخر بجلسة صالحة لا يرى غلاف غيره
  const other = await login(freshB.url, USER5, PWD5);
  const otherTok = String((other.res.json as any)?.session?.token ?? "");
  const foreign = await postAuthed(freshB.url, "/wrap/get", {}, { "x-session-token": otherTok });
  ok("12f) جلسة مستخدم آخر ⇒ 404 (لا يرى غيره)", foreign.status === 404, `status=${foreign.status}`);

  const rows = await sql(`select blob, alg from hesabati_opaque_wraps`) as unknown as Array<{ blob: string; alg: string }>;
  ok("12g) المخزَّن بايتات مغلقة مطابقة، وبدون أي نص صريح",
    rows.length === 1 && rows[0].blob === blob && rows[0].alg.startsWith("opaque-export"), `rows=${rows.length}`);

  const cols = await sql(`select column_name from information_schema.columns where table_name = 'hesabati_opaque_wraps'`) as unknown as Array<{ column_name: string }>;
  ok("12h) جدول الأغلفة بلا أي مفتاح",
    !cols.some((c) => ["mk", "master_key", "export_key", "password"].includes(c.column_name.toLowerCase())),
    cols.map((c) => c.column_name).join(","));
}

// ── 13) تدقيق الجلسات: لا مسار محمي بجلسة منتهية أو ملغاة ─────────────────
{
  const { SESSION_TTL_MS } = await import("./core.ts");
  ok("13a) مدة الجلسة = 30 يوماً", SESSION_TTL_MS === 30 * 24 * 60 * 60_000, `ms=${SESSION_TTL_MS}`);

  const U7 = "sess2.user@example.test";
  const P7 = "Hesabati2027s2";
  const reg = await register(freshB.url, U7, P7);
  const tok = String((reg.res.json as any)?.session?.token ?? "");
  ok("13b) التسجيل يصدر جلسة للمستخدم الجديد", tok.length >= 32, `len=${tok.length}`);

  const hash = await sha256hex(tok);
  const byHash = await sql(`select token_hash from hesabati_opaque_sessions where token_hash = '${hash}'`) as unknown as Array<{ token_hash: string }>;
  ok("13c) القاعدة تخزّن SHA-256 للرمز", byHash.length === 1, `rows=${byHash.length}`);

  const rawCount = await sql(`select count(*)::int as c from hesabati_opaque_sessions where token_hash = '${tok}'`) as unknown as Array<{ c: number }>;
  ok("13d) الرمز الخام لا يُخزَّن إطلاقاً", rawCount[0].c === 0);

  const auth = { "x-session-token": tok };
  const b1 = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(76))));
  const b2 = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(76))));
  const put1 = await postAuthed(freshB.url, "/wrap/put", { blob: b1 }, auth);
  const put2 = await postAuthed(freshB.url, "/wrap/put", { blob: b2 }, auth);
  const got2 = await postAuthed(freshB.url, "/wrap/get", {}, auth);
  ok("13e) الرفع المتكرر آمن ويستبدل الغلاف (إعادة محاولة)",
    put1.status === 200 && put2.status === 200 && (got2.json as any).blob === b2);

  // مستخدم آخر لا يرى غلاف غيره (المفتاح من الجلسة لا من الطلب)
  const regOther = await register(freshB.url, "sess3.user@example.test", "Hesabati2027s3");
  const tokOther = String((regOther.res.json as any)?.session?.token ?? "");
  const crossGet = await postAuthed(freshB.url, "/wrap/get", {}, { "x-session-token": tokOther });
  ok("13f) جلسة مستخدم آخر لا ترى غلاف غيره", crossGet.status === 404, `status=${crossGet.status}`);

  // انتهاء الصلاحية: كل المسارات المحمية تُرفض
  await sql(`update hesabati_opaque_sessions set exp = now() - interval '1 minute' where token_hash = '${hash}'`);
  const gExp = await postAuthed(freshB.url, "/wrap/get", {}, auth);
  const pExp = await postAuthed(freshB.url, "/wrap/put", { blob: b1 }, auth);
  const cExp = await postAuthed(freshB.url, "/session/check", { token: tok }, {});
  ok("13g) جلسة منتهية ⇒ 401 على /wrap/get و/wrap/put و/session/check",
    gExp.status === 401 && pExp.status === 401 && cExp.status === 401,
    `${gExp.status}/${pExp.status}/${cExp.status}`);

  const stillB2 = await sql(`select blob from hesabati_opaque_wraps where user_key = (select user_key from hesabati_opaque_sessions where token_hash = '${hash}')`) as unknown as Array<{ blob: string }>;
  ok("13h) الرفض لا يعدّل الغلاف المخزَّن", stillB2.length === 1 && stillB2[0].blob === b2);

  // إلغاء جلسة صالحة ثم محاولة كل المسارات
  const reg3 = await register(freshB.url, "sess4.user@example.test", "Hesabati2027s4");
  const tok3 = String((reg3.res.json as any)?.session?.token ?? "");
  const rev1 = await postAuthed(freshB.url, "/session/revoke", { token: tok3 }, {});
  const rev2 = await postAuthed(freshB.url, "/session/revoke", { token: tok3 }, {});
  const a3 = { "x-session-token": tok3 };
  const gRev = await postAuthed(freshB.url, "/wrap/get", {}, a3);
  const pRev = await postAuthed(freshB.url, "/wrap/put", { blob: b1 }, a3);
  const cRev = await postAuthed(freshB.url, "/session/check", { token: tok3 }, {});
  ok("13i) الإلغاء المتكرر آمن (idempotent)", rev1.status === 200 && rev2.status === 200);
  ok("13j) جلسة ملغاة ⇒ 401 على كل المسارات المحمية",
    gRev.status === 401 && pRev.status === 401 && cRev.status === 401,
    `${gRev.status}/${pRev.status}/${cRev.status}`);

  const noTok = await postAuthed(freshB.url, "/wrap/put", { blob: b1 }, {});
  ok("13k) بلا رمز ⇒ 401 (لا مسار محمي مفتوح)", noTok.status === 401);
}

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

  const loginStill = await login(noDiag.url, USER3, PWD3);
  ok("9j) الدخول يعمل بلا سرّ تشخيص", loginStill.ok, `status=${loginStill.res.status}`);
}

await stopAll();
console.log(`\n${fail === 0 ? "ALL PASSED" : "FAILURES"}: ${pass} passed, ${fail} failed`);
if (fail > 0) Deno.exit(1);
