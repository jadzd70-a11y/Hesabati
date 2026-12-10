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

/** يبني معالجاً كاملاً — يُستخدم في الإنتاج وفي الاختبار بنفس الكود. */
export async function buildHandler(opts: {
  wasmPath: string | URL;
  databaseUrl: string;
  setupSecret: Uint8Array;
  pepper: string;
}) {
  const core = await OpaqueCore.load(opts.wasmPath);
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
  };

  const handler = createHandler(deps);

  return {
    sql,
    // مكشوف للاختبار فقط: يسمح بمعرفة أي طبقة رفضت الطلب (لا يغيّر سلوك HTTP).
    wasm,
    core,
    async fetch(req: Request): Promise<Response> {
      if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORP });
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
  });
  Deno.serve((req) => app.fetch(req));
}

export { bytesToB64 };
