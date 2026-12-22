// Hesabati 2027 — دالة OPAQUE الإنتاجية (Supabase Edge Function).
//
// تحتاج فقط إلى:
//   OPAQUE_SETUP_B64        سرّ 32 بايت (يُولَّد مرة واحدة ويبقى ثابتاً للأبد)
//   OPAQUE_BUCKET_PEPPER    سرّ لبصمات المعرّفات وحدود المعدّل
//   DATABASE_URL            ويمنحه Supabase Edge تلقائياً
//
// لا تُسجَّل أي أسرار، ولا تُطبع أي أجسام طلبات. كل الأخطاء عامة.
//
// verify_jwt = false مقصود: مسارات التسجيل/الدخول عامة بطبيعتها، والحماية
// تأتي من: حدّان للمعدّل (IP + حساب)، معرّفات مبحوظة، أخطاء موحّدة،
// واستهلاك ذرّي للتدفقات. لا يوجد مسار واحد يكشف وجود حساب.

import { createHandler, type Deps } from "./core.ts";
import { createSql, createStore, fingerprint } from "./store.ts";
import { b64ToBytes, bytesToB64, OpaqueCore } from "./wasm.ts";

const CORP = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "content-type",
  "access-control-allow-methods": "POST, GET, OPTIONS",
  "cache-control": "no-store",
};

function required(name: string): string {
  const v = Deno.env.get(name);
  if (!v || v.length < 16) throw new Error(`missing ${name}`);
  return v;
}

/** بصمة WASM المختبَرة — أي بايت مختلف يمنع تشغيل الدالة كلياً. */
export const EXPECTED_WASM_SHA256 =
  "40f7332cda71e4315a371b636767ed23792bc277027ced0a691d828dc28c4165";

/** ترويسة سرّ التشخيص — لا تُسجَّل ولا تُعاد في أي استجابة. */
export const DIAG_HEADER = "x-diag-token";
const DIAG_MIN_LEN = 32;

/** مقارنة ثابتة الزمن: لا تكشف طول المطابقة عبر فروق التوقيت. */
export function sameSecret(a: string, b: string): boolean {
  const ea = new TextEncoder().encode(a);
  const eb = new TextEncoder().encode(b);
  let diff = ea.length ^ eb.length;
  const n = Math.max(ea.length, eb.length);
  for (let i = 0; i < n; i++) diff |= (ea[i] ?? 0) ^ (eb[i] ?? 0);
  return diff === 0;
}

/**
 * بوابة /selftest:
 *  - غير مُهيّأ (أو قصير) ⇒ false دائم ⇒ المسار يُعاد 404 كأنه غير موجود.
 *  - مُهيّأ ⇒ يجب تطابق تام مع الترويسة.
 */
export function diagAllowed(configured: string | undefined, provided: string | null): boolean {
  if (!configured || configured.length < DIAG_MIN_LEN) return false;
  if (!provided) return false;
  return sameSecret(configured, provided);
}

/** يبني معالجاً كاملاً — يُستخدم في الإنتاج وفي الاختبار بنفس الكود. */
export async function buildHandler(opts: {
  wasmPath: string | URL;
  databaseUrl: string;
  setupSecret: Uint8Array;
  pepper: string;
  expectedWasmSha256?: string;
  diagnosticToken?: string;
  /** ترويسة IP يضخّها وكيل موثوق؛ غير مضبوطة ⇒ لا حدّ IP (لا ثقة بالعميل). */
  trustedIpHeader?: string;
  sessionTtlMs?: number;
}) {
  const core = await OpaqueCore.load(opts.wasmPath, opts.expectedWasmSha256);
  core.setup(opts.setupSecret);

  const sql = createSql(opts.databaseUrl);
  const store = createStore(sql, opts.pepper);

  // معرّف OPAQUE = بصمة HMAC للاسم. يُستخدم في البروتوكول وفي القاعدة معاً،
  // فيبقى الاسم الحقيقي خارج الخادم تماماً، ويبقى التتبّع متسقاً بين النسخ.
  const opaqueId = (user: string) => fingerprint(opts.pepper, `opaque|${user}`);

  // الجسر بين عقدة النواة والمخزن الدائم: استيراد السجل قبل أي دخول.
  const wasm: Deps["wasm"] = {
    async regStart(user, ke1) {
      const msg = core.regStart(await opaqueId(user), ke1);
      return msg ? { ok: true, msg } : { ok: false, err: "reg_start" };
    },
    async regFinish(user, upload) {
      const id = await opaqueId(user);
      if (!core.regFinish(id, upload)) return { ok: false, err: "reg_finish" };
      const rec = core.exportRecord(id);
      if (!rec) return { ok: false, err: "record_missing" };
      return { ok: true, record: Array.from(b64ToBytes(rec)) };
    },
    async loginStartSeeded(user, ke1, seed) {
      const id = await opaqueId(user);
      const v = await store.getVerifier(user);
      if (!v) return { ok: false };
      try {
        core.importRecord(id, v.record);
      } catch {
        return { ok: false };
      }
      const msg = core.loginStart(id, ke1, seed);
      return msg ? { ok: true, msg } : { ok: false };
    },
    async loginFinishSeeded(userKey, ke1, seed, ke3) {
      // `userKey` هو معرّف OPAQUE نفسه العائد من consumeFlow.
      const v = await store.getVerifierByKey(userKey);
      if (!v) return { ok: false };
      try {
        core.importRecord(userKey, v.record);
      } catch {
        return { ok: false };
      }
      return { ok: core.loginFinish(userKey, ke1, seed, ke3) };
    },
  };

  const deps: Deps = {
    store,
    wasm,
    bucketFor: (raw) => fingerprint(opts.pepper, `bucket|${raw}`),
    trustedIpHeader: opts.trustedIpHeader,
    sessionTtlMs: opts.sessionTtlMs,
    identity: opaqueId,
  };

  // ── فحص ذاتي محمي ────────────────────────────────────────────────────────
  // يُنفّذ دورة كاملة (تسجيل + دخول + اشتقاق export_key) داخل ذاكرة هذه النسخة
  // فقط: بلا قاعدة بيانات، بلا حساب، بلا كتابة. النتيجة تُخزَّن بعد أول نداء.
  let selftestCache: Record<string, unknown> | null = null;

  async function runSelftest(): Promise<Record<string, unknown>> {
    if (selftestCache) return selftestCache;
    const t0 = Date.now();
    const pwd = "selftest-vector-not-a-secret"; // ليس سرّاً ولا كلمة مرور مستخدم
    const id = `selftest:${crypto.randomUUID()}`;
    const seed = Array.from(crypto.getRandomValues(new Uint8Array(32)));
    const steps: Record<string, unknown> = {};

    const c1 = core.raw({ op: "c_reg_start", pwd });
    steps.c_reg_start = { ok: c1.ok === true, bytes: c1.msg?.length ?? 0 };
    if (c1.ok !== true || !c1.msg || !c1.state) throw new Error("step:c_reg_start");

    const s1 = core.regStart(id, c1.msg);
    steps.s_reg_start = { ok: s1 !== null, bytes: s1?.length ?? 0 };
    if (!s1) throw new Error("step:s_reg_start");

    const c2 = core.raw({ op: "c_reg_finish", state: c1.state, pwd, msg: s1 });
    steps.c_reg_finish = { ok: c2.ok === true, bytes: c2.msg?.length ?? 0 };
    if (c2.ok !== true || !c2.msg) throw new Error("step:c_reg_finish");

    if (!core.regFinish(id, c2.msg)) throw new Error("step:s_reg_finish");
    steps.s_reg_finish = { ok: true };

    const rec = core.exportRecord(id);
    if (!rec) throw new Error("step:s_record_export");
    const recLen = atob(rec).length;
    steps.s_record_export = { ok: true, bytes: recLen };

    core.importRecord(id, rec);
    steps.s_record_import = { ok: true };

    // دورة دخول كاملة: تثبت أن export_key يُشتق فعلاً (64 بايت).
    const lc1 = core.raw({ op: "c_login_start", pwd });
    if (lc1.ok !== true || !lc1.msg || !lc1.state) throw new Error("step:c_login_start");
    steps.c_login_start = { ok: true, bytes: lc1.msg.length };

    const lmsg = core.loginStart(id, lc1.msg, seed);
    steps.s_login_start = { ok: lmsg !== null, bytes: lmsg?.length ?? 0 };
    if (!lmsg) throw new Error("step:s_login_start");

    const lc2 = core.raw({ op: "c_login_finish", state: lc1.state, pwd, msg: lmsg });
    const exportBytes = lc2.export?.length ?? 0;
    steps.c_login_finish = { ok: lc2.ok === true, bytes: lc2.msg?.length ?? 0, export_bytes: exportBytes };
    if (lc2.ok !== true || !lc2.msg) throw new Error("step:c_login_finish");
    if (exportBytes !== 64) throw new Error("step:export_key_size");

    const finished = core.loginFinish(id, lc1.msg, seed, lc2.msg);
    steps.s_login_finish = { ok: finished };
    if (!finished) throw new Error("step:s_login_finish");

    // تمييز صريح: مدخل غير صالح يُرفض ولا يمرّ صامتاً.
    const bad = core.raw({ op: "s_reg_finish", user: `bad:${crypto.randomUUID()}`, msg: [1, 2, 3] });
    steps.invalid_input_rejected = { ok: bad.ok === false };

    selftestCache = {
      ok: true,
      wasm: "ok",
      sha256: opts.expectedWasmSha256 ?? null,
      record_bytes: recLen,
      export_bytes: exportBytes,
      steps,
      ms: Date.now() - t0,
    };
    return selftestCache;
  }

  const handler = createHandler(deps);

  return {
    sql,
    // مكشوف للاختبار فقط: يسمح بمعرفة أي طبقة رفضت الطلب (لا يغيّر سلوك HTTP).
    wasm,
    core,
    async fetch(req: Request): Promise<Response> {
      if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORP });

      const p = new URL(req.url).pathname.replace(/^.*\/hesabati-opaque/, "");
      if (req.method === "GET" && p === "/selftest") {
        const jsonOut = (body: unknown, status: number) =>
          new Response(JSON.stringify(body), {
            status,
            headers: { ...CORP, "content-type": "application/json" },
          });
        // غير مُهيّأ ⇒ كأن المسار غير موجود (لا يكشف أنه موجود).
        if (!opts.diagnosticToken || opts.diagnosticToken.length < DIAG_MIN_LEN) {
          return jsonOut({ error: "invalid_request" }, 404);
        }
        if (!diagAllowed(opts.diagnosticToken, req.headers.get(DIAG_HEADER))) {
          return jsonOut({ error: "invalid_request" }, 401);
        }
        try {
          return jsonOut(await runSelftest(), 200);
        } catch (e) {
          return jsonOut({ ok: false, wasm: "error", step: (e as Error).message }, 500);
        }
      }

      let res: Response;
      try {
        res = await handler(req);
      } catch {
        res = new Response(JSON.stringify({ error: "invalid_request" }), {
          status: 500,
          headers: { "content-type": "application/json" },
        });
      }
      const headers = new Headers(res.headers);
      for (const [k, v] of Object.entries(CORP)) headers.set(k, v);
      return new Response(res.body, { status: res.status, headers });
    },
    async close() {
      await sql.end({ timeout: 5 });
    },
  };
}

if (import.meta.main) {
  const setupSecret = b64ToBytes(required("OPAQUE_SETUP_B64"));
  const app = await buildHandler({
    wasmPath: new URL("./opaque_core.wasm", import.meta.url),
    databaseUrl: required("DATABASE_URL"),
    setupSecret,
    pepper: required("OPAQUE_BUCKET_PEPPER"),
    expectedWasmSha256: (Deno.env.get("OPAQUE_WASM_SHA256") ?? EXPECTED_WASM_SHA256).toLowerCase(),
    diagnosticToken: Deno.env.get("OPAQUE_DIAGNOSTIC_TOKEN") ?? undefined,
    // لا تُقرأ x-forwarded-for: فقط ترويسة صريحة يضبطها المشغّل بعد إثبات مصدرها.
    trustedIpHeader: Deno.env.get("OPAQUE_TRUSTED_IP_HEADER") ?? undefined,
    sessionTtlMs: Number(Deno.env.get("OPAQUE_SESSION_TTL_MS") ?? "") || undefined,
  });
  Deno.serve((req) => app.fetch(req));
}

export { bytesToB64 };
