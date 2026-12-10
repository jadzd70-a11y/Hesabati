// اختبارات حِزمة WASM وبوابة التشخيص — بلا قاعدة بيانات وبلا شبكة.
//
// تُثبت أربعة أشياء لا يكفي /health لإثباتها:
//   a) WASM الصحيح يُحمَّل فعلاً وتُنفَّذ منه عملية حقيقية.
//   b) WASM ببصمة مختلفة يُرفض (لا تشغيل صامت لبايتات غير مختبَرة).
//   c) ملف WASM مفقود يعطي خطأً صريحاً (wasm_missing) لا انهياراً غامضاً.
//   d) بوابة /selftest لا تسمح بأي وصول دون سرّ تشخيص صحيح.
//
// التشغيل: deno test -A supabase/functions/hesabati-opaque/wasm_test.ts

import { diagAllowed, EXPECTED_WASM_SHA256, sameSecret } from "./index.ts";
import { OpaqueCore } from "./wasm.ts";

const WASM = new URL("./opaque_core.wasm", import.meta.url);

let pass = 0, fail = 0;
function ok(name: string, cond: boolean, extra = "") {
  if (cond) {
    pass++;
    console.log(`PASS  ${name}${extra ? "  — " + extra : ""}`);
  } else {
    fail++;
    console.log(`FAIL  ${name}${extra ? "  — " + extra : ""}`);
  }
}

async function rejectsWith(fn: () => Promise<unknown>): Promise<string> {
  try {
    await fn();
    return "";
  } catch (e) {
    return String((e as Error).message ?? e);
  }
}

// ── a) التحميل الصحيح + تنفيذ عملية حقيقية ─────────────────────────────────
{
  const core = await (async () => {
    try {
      return await OpaqueCore.load(WASM, EXPECTED_WASM_SHA256);
    } catch (e) {
      ok("a1) WASM المختبَر يُحمَّل بالبصمة الصحيحة", false, String((e as Error).message));
      throw e;
    }
  })();
  ok("a1) WASM المختبَر يُحمَّل بالبصمة الصحيحة", true, `sha256=${EXPECTED_WASM_SHA256.slice(0, 12)}…`);

  // عملية حقيقية داخل النواة: توليد طلب تسجيل عميل.
  const r = core.raw({ op: "c_reg_start", pwd: "wasm-test-vector" });
  ok(
    "a2) عملية WASM نُفِّذت وأعادت رسالة",
    r.ok === true && (r.msg?.length ?? 0) > 0 && typeof r.state === "string",
    `bytes=${r.msg?.length ?? 0}`,
  );

  // خطأ منطقي حقيقي يعود من النواة (لا ينجح كل شيء تلقائياً).
  const bad = core.raw({ op: "s_reg_finish", user: "no-such-state", msg: [1, 2, 3] });
  ok("a3) مدخل غير صالح يُرفض من النواة", bad.ok === false);
}

// ── b) بصمة خاطئة ⇒ رفض ───────────────────────────────────────────────────
{
  const wrong = "0".repeat(64);
  const msg = await rejectsWith(() => OpaqueCore.load(WASM, wrong));
  ok("b) بصمة خاطئة تُرفض", msg.startsWith("wasm_digest_mismatch"), msg || "no error");
}

// ── c) ملف مفقود ⇒ خطأ صريح ───────────────────────────────────────────────
{
  const msg = await rejectsWith(() =>
    OpaqueCore.load(new URL("./definitely_missing.wasm", import.meta.url), EXPECTED_WASM_SHA256)
  );
  ok("c) ملف WASM مفقود يعطي wasm_missing", msg === "wasm_missing", msg || "no error");
}

// ── d) بوابة التشخيص ──────────────────────────────────────────────────────
{
  const TOKEN = "diag-token-for-tests-0123456789abcdef";
  ok("d1) غير مُهيّأ ⇒ ممنوع", diagAllowed(undefined, TOKEN) === false);
  ok("d2) قصير جداً ⇒ ممنوع", diagAllowed("short", "short") === false);
  ok("d3) بلا ترويسة ⇒ ممنوع", diagAllowed(TOKEN, null) === false);
  ok("d4) سرّ خاطئ ⇒ ممنوع", diagAllowed(TOKEN, TOKEN.slice(0, -1) + "X") === false);
  ok("d5) سرّ صحيح ⇒ مسموح", diagAllowed(TOKEN, TOKEN) === true);
  ok(
    "d6) المقارنة ثابتة الزمن (لا تطابق جزئي)",
    sameSecret(TOKEN + "x", TOKEN) === false && sameSecret(TOKEN, TOKEN) === true,
  );
}

// ── e) ABI: export_key عند التسجيل (بعد إصلاح c_reg_finish) ────────────────
{
  const core = await OpaqueCore.load(WASM, EXPECTED_WASM_SHA256);
  core.setup(new Uint8Array(32).map((_, i) => (i * 5 + 3) & 0xff));
  const pwd = "abi-vector-not-a-secret";
  const c1 = core.raw({ op: "c_reg_start", pwd });
  ok("e1) c_reg_start يعيد state+msg وبلا export", c1.ok === true && !!c1.state && c1.export === undefined);
  const s1 = core.regStart("abi:user", c1.msg!);
  ok("e2) s_reg_start يعيد رسالة الخادم", s1 !== null);
  const c2 = core.raw({ op: "c_reg_finish", state: c1.state, pwd, msg: s1! });
  ok("e3) c_reg_finish يعيد export_key = 64 بايت", c2.export?.length === 64, `export=${c2.export?.length ?? "undefined"}`);
  ok("e4) c_reg_finish يعيد upload أيضاً", c2.ok === true && (c2.msg?.length ?? 0) > 0, `upload=${c2.msg?.length ?? 0}`);
}

console.log(`\n${fail === 0 ? "ALL PASSED" : "FAILURES"}: ${pass} passed, ${fail} failed`);
if (fail > 0) Deno.exit(1);
