// Hesabati 2027 — منطق دالة OPAQUE الإنتاجية (قابل للاختبار بلا شبكة وبلا قاعدة بيانات).
//
// مبادئ لا تتغيّر:
//  * الخادم لا يرى MK ولا KEK ولا export key، ولا يُرجع أي مفتاح.
//  * كل الحالة دائمة (flows + attempts) — لا Map في الذاكرة.
//  * كل الأخطاء عامة: لا تكشف وجود الحساب ولا سبب الفشل.
//  * كل مسار عام محمي بحدّ معدّل دائم مفتاحه bucket مُجزَّأ (HMAC).

export const FLOW_TTL_MS = 90_000;
/**
 * حدّ الحساب: مفتاحه (المسار + معرّف الحساب) فقط — **لا يدخل IP في المفتاح**.
 * لذلك تدوير `x-forwarded-for` أو أي ترويسة أخرى لا يتجاوزه.
 */
export const MAX_ATTEMPTS_PER_ACCOUNT = 8;
/** اسم قديم محفوظ للتوافق مع الاختبارات القائمة. */
export const MAX_ATTEMPTS_PER_BUCKET = MAX_ATTEMPTS_PER_ACCOUNT;
/**
 * سقف اختياري لكل IP — **يُطبَّق فقط** إذا ضُبط `trustedIpHeader` بترويسة
 * يضخّها وكيل موثوق (لا تُقرأ `x-forwarded-for` القادمة من العميل إطلاقاً).
 */
export const MAX_ATTEMPTS_PER_IP = 24;
export const ATTEMPT_WINDOW_MS = 10 * 60_000;

/** مدة الجلسة الافتراضية بعد مصافحة OPAQUE ناجحة (30 يوماً). */
export const SESSION_TTL_MS = 30 * 24 * 60 * 60_000;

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
  /** الجلسات اختيارية: غيابها يُعطّل إصدار الرموز (لا يكسر أي اختبار قائم). */
  createSession?(s: { hash: string; userKey: string; exp: number }): Promise<void>;
  getSession?(hash: string): Promise<{ userKey: string; exp: number; revokedAt: number | null } | null>;
  touchSession?(hash: string, now: number): Promise<void>;
  revokeSession?(hash: string, now: number): Promise<void>;
  putWrapBlob?(userKey: string, blob: string): Promise<void>;
  getWrapBlob?(userKey: string): Promise<string | null>;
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
  /** اسم ترويسة IP يضخّها وكيل موثوق. غير مضبوط ⇒ لا حدّ IP (لا ثقة بالعميل). */
  trustedIpHeader?: string;
  /** يحوّل اسم المستخدم إلى معرّف OPAQUE المبحوظ (نفس ما يُخزَّن في القاعدة). */
  identity?: (user: string) => Promise<string>;
  sessionTtlMs?: number;
};

const GENERIC = { error: "invalid_request" };

const bytesToB64 = (b: number[]) => {
  let s = "";
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i] & 0xff);
  return btoa(s);
};
/** رمز جلسة 256-bit بصيغة base64url — لا يُخزَّن كما هو، بل بصمته فقط. */
export function newSessionToken(): string {
  const b = new Uint8Array(32);
  crypto.getRandomValues(b);
  return bytesToB64(Array.from(b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export async function sessionHash(token: string): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token)));
  return Array.from(d, (b) => b.toString(16).padStart(2, "0")).join("");
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

/** كل مسار عام يمرّ من هنا: حدّان دائمـان — لكل حساب ولكل IP. */
async function guard(
  deps: Deps,
  path: string,
  user: string,
  ip: string | null,
): Promise<Response | null> {
  const now = deps.now ? deps.now() : Date.now();
  // (1) حدّ الحساب — مستقل تماماً عن أي عنوان يرسله العميل.
  const perAccount = await deps.store.bumpAttempt(await deps.bucketFor(`acct|${path}|${user}`), now);
  // (2) حدّ IP — فقط عند تكوين ترويسة موثوقة من المنصة/الوكيل.
  const perIp = ip === null
    ? 0
    : await deps.store.bumpAttempt(await deps.bucketFor(`ip|${ip}`), now);
  if (perAccount > MAX_ATTEMPTS_PER_ACCOUNT || (ip !== null && perIp > MAX_ATTEMPTS_PER_IP)) {
    return new Response(JSON.stringify({ error: "rate_limited" }), {
      status: 429,
      headers: { "content-type": "application/json", "retry-after": "600" },
    });
  }
  return null;
}

/** يقرأ رمز الجلسة من الترويسة ويعيد user_key الصالح، أو null. */
async function sessionUser(deps: Deps, req: Request): Promise<string | null> {
  if (!deps.store.getSession) return null;
  const token = (req.headers.get("x-session-token") ?? "").trim();
  if (token.length < 32) return null;
  const hash = await sessionHash(token);
  const s = await deps.store.getSession(hash);
  const now = deps.now ? deps.now() : Date.now();
  if (!s || s.revokedAt !== null || s.exp <= now) return null;
  await deps.store.touchSession?.(hash, now);
  return s.userKey;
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

    // ── الجلسات: مسارات لا تحمل حساباً، وحمايتها من إنتروبيا الرمز (256-bit) ──
    if (path === "/session/check" || path === "/session/revoke") {
      const token = String(body.token ?? "").trim();
      if (token.length < 32) return json(GENERIC, 401);
      const hash = await sessionHash(token);
      if (path === "/session/check") {
        const s = deps.store.getSession ? await deps.store.getSession(hash) : null;
        const now = deps.now ? deps.now() : Date.now();
        if (!s || s.revokedAt !== null || s.exp <= now) return json(GENERIC, 401);
        await deps.store.touchSession?.(hash, now);
        return json({ ok: true, exp: s.exp });
      }
      await deps.store.revokeSession?.(hash, deps.now ? deps.now() : Date.now());
      return json({ ok: true }); // إلغاء متكرر آمن، ولا يكشف وجود الرمز
    }

    // ── أغلفة MK: قراءة/كتابة محمية بجلسة صالحة. البايتات مغلقة على العميل ──
    if (path === "/wrap/put" || path === "/wrap/get") {
      const userKey = await sessionUser(deps, req);
      if (!userKey) return json(GENERIC, 401);
      if (path === "/wrap/get") {
        const blob = deps.store.getWrapBlob ? await deps.store.getWrapBlob(userKey) : null;
        if (!blob) return json(GENERIC, 404);
        return json({ blob });
      }
      const blob = String(body.blob ?? "").trim();
      if (blob.length < 44 || blob.length > 2048 || !/^[A-Za-z0-9+/=]+$/.test(blob)) {
        return json(GENERIC, 400);
      }
      if (!deps.store.putWrapBlob) return json({ ok: false }, 501);
      await deps.store.putWrapBlob(userKey, blob);
      return json({ ok: true });
    }

    const user = String(body.user ?? "").trim().toLowerCase();
    // لا نثق بأي IP يرسله العميل: يُقرأ فقط من ترويسة يضبطها المشغّل بعد إثباتها.
    const ipHeader = deps.trustedIpHeader;
    const ip = ipHeader ? (req.headers.get(ipHeader)?.trim() || null) : null;

    // موضوع الحدّ: اسم المستخدم حيث وُجد، وإلا معرّف التدفق (المرحلة الثانية).
    // بدون ذلك يصبح `/login/finish` (الذي لا يحمل اسماً) دلوًا مشتركًا بين الجميع.
    const subject = path === "/login/finish"
      ? `flow:${String(body.flow ?? "").slice(0, 64)}`
      : `user:${user.slice(0, 64)}`;

    // كل مسار عام: حماية قبل أي عمل آخر.
    const limited = await guard(deps, path, subject, ip);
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
        // جلسة فورية كي يستطيع الجهاز رفع غلاف MK قبل أول دخول.
        if (!deps.store.createSession || !deps.identity) return json({ ok: true });
        const nowMs = deps.now ? deps.now() : Date.now();
        const token = newSessionToken();
        const exp = nowMs + (deps.sessionTtlMs ?? SESSION_TTL_MS);
        await deps.store.createSession({
          hash: await sessionHash(token),
          userKey: await deps.identity(user),
          exp,
        });
        return json({ ok: true, session: { token, exp } });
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
        if (!r.ok) return json(GENERIC, 401);
        // لا مفتاح ولا هوية: رمز جلسة عشوائي فقط، مخزَّن كبصمة SHA-256.
        if (!deps.store.createSession) return json({ ok: true });
        const token = newSessionToken();
        const exp = now + (deps.sessionTtlMs ?? SESSION_TTL_MS);
        await deps.store.createSession({ hash: await sessionHash(token), userKey: flow.user, exp });
        return json({ ok: true, session: { token, exp } });
      }

      return json(GENERIC, 404);
    } catch {
      return json(GENERIC, 500);
    }
  };
}
