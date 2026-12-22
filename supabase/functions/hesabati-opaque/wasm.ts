// جسر Deno ↔ نواة OPAQUE المترجمة إلى wasm32.
//
// الوضع «بلا حالة»: كل استدعاء يحمّل مفتاح الخادم من سرّ البيئة (مشتقاً
// حتمياً)، ويستورد سجل المُثبِّت من Postgres. لذلك أي نسخة Edge — وأي إعادة
// تشغيل — ترى نفس الهوية ونفس الحسابات.
//
// ABI: poc_alloc(len) · poc_dealloc(ptr,len) · poc_handle(ptr,len) -> (ptr<<32)|len
// الاستيراد الوحيد من المضيف: env.host_random(ptr,len) لتغذية العشوائية.

const OP_SETUP = "s_setup_from_secret";
const OP_REG_START = "s_reg_start";
const OP_REG_FINISH = "s_reg_finish";
const OP_RECORD_IMPORT = "s_record_import";
const OP_RECORD_EXPORT = "s_record_export";
const OP_LOGIN_START = "s_login_start_seeded";
const OP_LOGIN_FINISH = "s_login_finish_seeded";

type Exports = {
  memory: WebAssembly.Memory;
  poc_alloc: (len: number) => number;
  poc_dealloc: (ptr: number, len: number) => void;
  poc_handle: (ptr: number, len: number) => bigint;
};

type Raw = {
  ok?: boolean;
  err?: string;
  /** نص الخطأ الأصلي — للتشخيص المحلي فقط، ولا يمرّ إلى HTTP. */
  errText?: string;
  msg?: number[];
  blob?: number[];
  state?: string;
  /** يعود من c_login_finish / c_reg_finish: 64 بايت (session_key / export_key). */
  session?: number[];
  export?: number[];
  /** يعود من op=unwrap (المفتاح الرئيسي المفكوك) — للاختبار المحلي فقط. */
  mk?: number[];
  has_user?: boolean;
};

const enc = new TextEncoder();
const dec = new TextDecoder();

export class OpaqueCore {
  private constructor(private readonly x: Exports) {}

  /** نسخة مستقلة تماماً — تُحاكي «نسخة Edge أخرى» في الاختبارات. */
  static async load(wasmPath: string | URL, expectedSha256?: string): Promise<OpaqueCore> {
    // النوع يُستنتج (Uint8Array<ArrayBuffer>) ليقبله crypto.subtle وWebAssembly.compile.
    const bytes = await Deno.readFile(wasmPath).catch(() => {
      throw new Error("wasm_missing"); // الملف غير موجود في الحزمة المرفوعة
    });
    if (expectedSha256) {
      const d = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
      const hex = Array.from(d, (b) => b.toString(16).padStart(2, "0")).join("");
      if (hex !== expectedSha256.toLowerCase()) {
        throw new Error(`wasm_digest_mismatch:${hex.slice(0, 12)}`);
      }
    }
    const module = await WebAssembly.compile(bytes);
    let exportsRef: Exports | null = null;
    const instance = await WebAssembly.instantiate(module, {
      env: {
        host_random(ptr: number, len: number) {
          const x = exportsRef;
          if (!x) throw new Error("rng before init");
          const view = new Uint8Array(x.memory.buffer, ptr, len);
          crypto.getRandomValues(view);
        },
      },
    });
    exportsRef = instance.exports as unknown as Exports;
    return new OpaqueCore(exportsRef);
  }

  private call(req: Record<string, unknown>): Raw {
    const input = enc.encode(JSON.stringify(req));
    const inPtr = this.x.poc_alloc(input.length);
    new Uint8Array(this.x.memory.buffer, inPtr, input.length).set(input);
    let packed: bigint;
    try {
      packed = this.x.poc_handle(inPtr, input.length);
    } finally {
      this.x.poc_dealloc(inPtr, input.length);
    }
    const outPtr = Number(packed >> 32n);
    const outLen = Number(packed & 0xffffffffn);
    const text = dec.decode(new Uint8Array(this.x.memory.buffer, outPtr, outLen));
    this.x.poc_dealloc(outPtr, outLen);
    const parsed = JSON.parse(text) as Raw;
    if (parsed.ok !== true && parsed.err) {
      // لا نُسرّب نص الخطأ الأصلي إلى الخارج؛ نعيد خطأً عاماً.
      return { ok: false, err: "core_error", errText: parsed.err };
    }
    return parsed;
  }

  /** يهيّئ مفتاح الخادم من السرّ المشترك — نفس النتيجة في كل نسخة. */
  setup(secret: Uint8Array): void {
    const r = this.call({ op: OP_SETUP, blob: Array.from(secret) });
    if (!r.ok) throw new Error("setup_failed");
  }

  /** استدعاء خام (يُستخدم لنصف العميل في اختبار التكامل). */
  raw(req: Record<string, unknown>): Raw {
    return this.call(req);
  }

  importRecord(userKey: string, recordB64: string): void {
    const r = this.call({ op: OP_RECORD_IMPORT, user: userKey, blob: Array.from(b64ToBytes(recordB64)) });
    if (!r.ok) throw new Error("record_import_failed");
  }

  exportRecord(userKey: string): string | null {
    const r = this.call({ op: OP_RECORD_EXPORT, user: userKey });
    if (!r.ok || !r.blob || r.blob.length === 0) return null;
    return bytesToB64(r.blob);
  }

  regStart(userKey: string, ke1: number[]): number[] | null {
    const r = this.call({ op: OP_REG_START, user: userKey, msg: ke1 });
    return r.ok && r.msg ? r.msg : null;
  }

  regFinish(userKey: string, upload: number[]): boolean {
    const r = this.call({ op: OP_REG_FINISH, user: userKey, msg: upload });
    return r.ok === true;
  }

  loginStart(userKey: string, ke1: number[], seed: number[]): number[] | null {
    const r = this.call({ op: OP_LOGIN_START, user: userKey, msg: ke1, seed });
    return r.ok && r.msg ? r.msg : null;
  }

  loginFinish(userKey: string, ke1: number[], seed: number[], ke3: number[]): boolean {
    // ABI: `blob` = KE1 (لإعادة بناء الحالة حتمياً)، `msg` = KE3.
    const r = this.call({ op: OP_LOGIN_FINISH, user: userKey, blob: ke1, msg: ke3, seed });
    return r.ok === true;
  }
}

export function bytesToB64(b: ArrayLike<number>): string {
  let s = "";
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i] & 0xff);
  return btoa(s);
}

export function b64ToBytes(s: string): Uint8Array {
  const raw = atob(s);
  const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}
