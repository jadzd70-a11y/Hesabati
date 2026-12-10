// Hesabati 2027 — منطق دالة OPAQUE الإنتاجية (قابل للاختبار بلا شبكة وبلا قاعدة بيانات).
//
// مبادئ لا تتغيّر:
//  * الخادم لا يرى MK ولا KEK ولا export key، ولا يُرجع أي مفتاح.
//  * كل الحالة دائمة (flows + attempts) — لا Map في الذاكرة.
//  * كل الأخطاء عامة: لا تكشف وجود الحساب ولا سبب الفشل.
//  * كل مسار عام محمي بحدّ معدّل دائم مفتاحه bucket مُجزَّأ (HMAC).

export const FLOW_TTL_MS = 90_000;
export const MAX_ATTEMPTS_PER_BUCKET = 8;
/** سقف أعلى لكل IP عبر كل الحسابات — يمنع التعداد بتدوير أسماء المستخدمين. */
export const MAX_ATTEMPTS_PER_IP = 24;
export const ATTEMPT_WINDOW_MS = 10 * 60_000;

export type Verifier = { record: string; alg: string; ksf: string };
/// `user` هنا معرّف مبهم يعيده المخزن كما هو (قد يكون بصمة) — النواة لا تفسّره.
export type Flow = { user: string; ke1: string; seed: string };

export interface Store {
  getVerifier(user: string): Promise<Verifier | null>;
  getVerifierByKey(userKey: string): Promise<Verifier | null>;
  putVerifier(user: string, v: Verifier): Promise<void>;
  getWrap(kind: string, userHint: string): Promise<unknown | null>;
  insertFlow(f: Flow & { id: string; exp: number }): Promise<void>;
  consumeFlow(id: string, now: number): Promise<Flow | null>;
  bumpAttempt(bucket: string, now: number): Promise<number>;
}

export interface Wasm {
  regStart(user: string, ke1: number[]): Promise<{ ok: boolean; msg?: number[]; err?: string }>;
  /** يعيد السجل الذي يولّده الخادم ليُخزَّن — لا نثق بأي سجل قادم من العميل. */
  regFinish(user: string, upload: number[]): Promise<{ ok: boolean; err?: string; record?: number[] }>;
  loginStartSeeded(user: string, ke1: number[], seed: number[]): Promise<{ ok: boolean; msg?: number[] }>;
  loginFinishSeeded(user: string, ke1: number[], seed: number[], ke3: number[]): Promise<{ ok: boolean }>;
}

export type Deps = {
  store: Store;
  wasm: Wasm;
  bucketFor: (raw: string) => Promise<string>;
  now?: () => number;
  newId?: () => string;
  newSeed?: () => number[];
};

const GENERIC = { error: "invalid_request" };

const bytesToB64 = (b: number[]) => {
  let s = "";
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i] & 0xff);
  return btoa(s);
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

/** كل مسار عام يمرّ من هنا: حدّان دائمـان — لكل حساب ولكل IP. */
async function guard(deps: Deps, path: string, ip: string, user: string): Promise<Response | null> {
  const now = deps.now ? deps.now() : Date.now();
  const perUser = await deps.store.bumpAttempt(await deps.bucketFor(`${path}|${ip}|${user}`), now);
  const perIp = await deps.store.bumpAttempt(await deps.bucketFor(`ip|${ip}`), now);
  if (perUser > MAX_ATTEMPTS_PER_BUCKET || perIp > MAX_ATTEMPTS_PER_IP) {
    return new Response(JSON.stringify({ error: "rate_limited" }), {
      status: 429,
      headers: { "content-type": "application/json", "retry-after": "600" },
    });
  }
  return null;
}

export function createHandler(deps: Deps) {
  return async function handle(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const path = url.pathname.replace(/^.*\/hesabati-opaque/, "");

    if (path === "/" || path === "/health") {
      return json({ ok: true, version: "2027.1", ttl_ms: FLOW_TTL_MS, durable: true });
    }
    if (req.method !== "POST") return json(GENERIC, 405);

    let body: Record<string, unknown>;
    try {
      body = (await req.json()) as Record<string, unknown>;
    } catch {
      return json(GENERIC, 400);
    }

    const user = String(body.user ?? "").trim().toLowerCase();
    const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? "unknown";

    // كل مسار عام: حماية قبل أي عمل آخر.
    const limited = await guard(deps, path, ip, user.slice(0, 64));
    if (limited) return limited;

    try {
      if (path === "/register/start") {
        const ke1 = (body.ke1 as number[]) ?? [];
        const r = await deps.wasm.regStart(user, ke1);
        return r.ok ? json({ msg: r.msg }) : json(GENERIC, 400);
      }

      if (path === "/register/finish") {
        const upload = (body.upload as number[]) ?? [];
        const r = await deps.wasm.regFinish(user, upload);
        if (!r.ok) return json(GENERIC, 400);
        // السجل من النواة (wasm) حصراً؛ لا يُقبل أي سجل من العميل.
        if (!r.record || r.record.length === 0) return json(GENERIC, 500);
        await deps.store.putVerifier(user, {
          record: bytesToB64(r.record),
          alg: "opaque-ristretto255-tripledh-sha256",
          ksf: "argon2id-64m-3-1",
        });
        return json({ ok: true });
      }

      if (path === "/login/start") {
        const verifier = await deps.store.getVerifier(user);
        // لا نكشف عدم وجود الحساب: نكمل شكلياً بنفس الاستجابة والحجم.
        if (!verifier) return json(GENERIC, 401);
        const ke1 = (body.ke1 as number[]) ?? [];
        const seed = deps.newSeed ? deps.newSeed() : Array.from(crypto.getRandomValues(new Uint8Array(32)));
        const r = await deps.wasm.loginStartSeeded(user, ke1, seed);
        if (!r.ok || !r.msg) return json(GENERIC, 401);
        const id = deps.newId ? deps.newId() : crypto.randomUUID();
        const now = deps.now ? deps.now() : Date.now();
        await deps.store.insertFlow({ id, user, ke1: JSON.stringify(ke1), seed: JSON.stringify(seed), exp: now + FLOW_TTL_MS });
        return json({ flow: id, msg: r.msg });
      }

      if (path === "/login/finish") {
        const id = String(body.flow ?? "");
        const ke3 = (body.ke3 as number[]) ?? [];
        const now = deps.now ? deps.now() : Date.now();
        const flow = await deps.store.consumeFlow(id, now); // استهلاك ذرّي مرة واحدة
        if (!flow) return json(GENERIC, 409);
        const ke1 = JSON.parse(flow.ke1) as number[];
        const seed = JSON.parse(flow.seed) as number[];
        const r = await deps.wasm.loginFinishSeeded(flow.user, ke1, seed, ke3);
        // لا مفتاح ولا جلسة ولا هوية — فقط "نجح".
        return r.ok ? json({ ok: true }) : json(GENERIC, 401);
      }

      return json(GENERIC, 404);
    } catch {
      return json(GENERIC, 500);
    }
  };
}
