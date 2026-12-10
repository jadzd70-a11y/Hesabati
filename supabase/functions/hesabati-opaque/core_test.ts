// اختبارات مستقلة لدالة hesabati-opaque — بلا شبكة، بلا قاعدة بيانات، بلا wasm حقيقي.
// deno test -A supabase/functions/hesabati-opaque/core_test.ts
import { ATTEMPT_WINDOW_MS, createHandler, FLOW_TTL_MS, type Deps, type Flow, MAX_ATTEMPTS_PER_BUCKET, type Verifier } from "./core.ts";

const res = (b: boolean) => b;
let pass = 0, fail = 0;
function ok(name: string, cond: boolean, extra = "") {
  if (cond) { pass++; console.log(`PASS  ${name}${extra ? "  — " + extra : ""}`); }
  else { fail++; console.log(`FAIL  ${name}${extra ? "  — " + extra : ""}`); }
}

/** مخزن وهمي دائم — يشارك بين نسخ "الدالة" لمحاكاة الحالة المستمرة. */
class FakeStore {
  verifiers = new Map<string, Verifier>();
  flows = new Map<string, Flow & { id: string; exp: number }>();
  attempts = new Map<string, { n: number; t: number }>();
  async getVerifier(u: string) { return this.verifiers.get(u) ?? null; }
  async putVerifier(u: string, v: Verifier) { this.verifiers.set(u, v); }
  async getWrap() { return null; }
  async insertFlow(f: Flow & { id: string; exp: number }) { this.flows.set(f.id, f); }
  async consumeFlow(id: string, now: number) {
    const f = this.flows.get(id);
    if (!f) return null;
    this.flows.delete(id);            // استهلاك ذرّي: يختفي فور الاستخدام
    if (f.exp < now) return null;     // منتهي الصلاحية
    return f;
  }
  async bumpAttempt(b: string, now: number) {
    const cur = this.attempts.get(b);
    if (!cur || now - cur.t > ATTEMPT_WINDOW_MS) { this.attempts.set(b, { n: 1, t: now }); return 1; }
    cur.n++;
    return cur.n;
  }
}

const fakeWasm = {
  async regStart() { return { ok: true, msg: [1, 2, 3] }; },
  // النواة تعيد السجل الخادمي — وهو المصدر الوحيد الموثوق.
  async regFinish() { return { ok: true, record: [72, 83, 66] }; },
  async loginStartSeeded() { return { ok: true, msg: [9, 9, 9] }; },
  async loginFinishSeeded(_u: string, _k: number[], _s: number[], ke3: number[]) {
    return { ok: ke3.length === 2 };
  },
};

function deps(store: FakeStore, t = 1_000_000): Deps {
  let n = 0;
  return {
    store: store as unknown as Deps["store"],
    wasm: fakeWasm,
    bucketFor: async (raw: string) => raw,          // مفتاح مُجزَّأ في الإنتاج
    now: () => t,
    newId: () => `flow-${++n}`,
    newSeed: () => [7, 7, 7],
    // في الإنتاج لا تُضبط إلا بعد إثبات أن الترويسة تضخّها المنصة.
    trustedIpHeader: "x-test-ip",
  };
}

const post = (h: (r: Request) => Promise<Response>, path: string, body: unknown, ip = "1.1.1.1") =>
  h(new Request(`https://x.supabase.co/hesabati-opaque${path}`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-forwarded-for": ip, // ترويسة يرسلها العميل — لا يعتمد عليها الحدّ
      "x-test-ip": ip,       // تُحاكي ترويسة وكيل موثوق في هذه الاختبارات
    },
    body: JSON.stringify(body),
  }));

Deno.test("health", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  const r = await h(new Request("https://x.supabase.co/hesabati-opaque/health"));
  const j = await r.json();
  ok("health ok + durable", res(j.ok === true && j.durable === true));
});

Deno.test("registration stores a verifier and returns no keys", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  await post(h, "/register/finish", { user: "a@x", upload: [1], record: "rec" });
  ok("verifier persisted", store.verifiers.has("a@x"));
  ok("verifier carries the core record, not a client string",
    store.verifiers.get("a@x")!.record === btoa("HSB"));
  const body = await (await post(h, "/register/start", { user: "a@x", ke1: [1] })).json();
  ok("register/start returns only a message", Object.keys(body).every((k) => k === "msg"));
});

Deno.test("unknown account is indistinguishable from a wrong password", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  const unknown = await post(h, "/login/start", { user: "nobody@x", ke1: [1] });
  ok("unknown user -> generic 401", res(unknown.status === 401), `status=${unknown.status}`);
  const unknownBody = await unknown.json();
  ok("body carries no hint", res(JSON.stringify(unknownBody) === JSON.stringify({ error: "invalid_request" })));
});

Deno.test("flow is single-use even under concurrency", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  store.verifiers.set("a@x", { record: "r", alg: "a", ksf: "k" });
  const start = await (await post(h, "/login/start", { user: "a@x", ke1: [1] }, "2.2.2.2")).json();
  const results = await Promise.all(
    Array.from({ length: 20 }, () => post(h, "/login/finish", { flow: start.flow, ke3: [1, 2] }, "2.2.2.2")),
  );
  const oks = results.filter((r) => r.status === 200).length;
  ok("exactly one KE3 is accepted", res(oks === 1), `accepted=${oks}/20`);
  const rest = results.filter((r) => r.status !== 200).map((r) => r.status);
  ok("the rest are refused (409 consumed / 429 limited)",
     res(rest.every((s) => s === 409 || s === 429)) && res(rest.length === 19), rest.join(","));
});

Deno.test("expired flow is refused", async () => {
  const store = new FakeStore();
  const d = deps(store);
  const h = createHandler(d);
  store.verifiers.set("a@x", { record: "r", alg: "a", ksf: "k" });
  const start = await (await post(h, "/login/start", { user: "a@x", ke1: [1] })).json();
  d.now = () => 1_000_000 + FLOW_TTL_MS + 1;
  const late = await post(d && createHandler(d), "/login/finish", { flow: start.flow, ke3: [1, 2] });
  ok("flow after TTL -> 409", res(late.status === 409));
});

Deno.test("rate limiting survives across function instances", async () => {
  const store = new FakeStore();
  const h1 = createHandler(deps(store));
  const h2 = createHandler(deps(store));   // "نسخة أخرى" من الدالة
  let last = 0;
  for (let i = 0; i <= MAX_ATTEMPTS_PER_BUCKET; i++) {
    const r = i % 2 === 0 ? await post(h1, "/login/start", { user: "b@x", ke1: [1] }, "3.3.3.3")
                          : await post(h2, "/login/start", { user: "b@x", ke1: [1] }, "3.3.3.3");
    last = r.status;
  }
  ok("bucket is shared between instances", res(last === 429), `last=${last}`);
});

Deno.test("one IP cannot hammer many accounts", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  let limited = 0;
  for (let i = 0; i < 40; i++) {
    const r = await post(h, "/login/start", { user: `u${i}@x`, ke1: [1] }, "4.4.4.4");
    if (r.status === 429) limited++;
  }
  ok("enumeration over one IP is blocked", res(limited > 0), `limited=${limited}/40`);
});

Deno.test("rotating x-forwarded-for cannot bypass the account limit", async () => {
  const store = new FakeStore();
  const d = deps(store);
  delete d.trustedIpHeader; // أسوأ حالة: لا ترويسة موثوقة إطلاقاً
  const h = createHandler(d);
  let codes: number[] = [];
  for (let i = 0; i < 12; i++) {
    const r = await post(h, "/login/start", { user: "rot@x", ke1: [1] }, `172.16.0.${i}`);
    codes.push(r.status);
  }
  const limited = codes.filter((c) => c === 429).length;
  ok(
    "same account is limited despite a fresh IP per request",
    codes.slice(0, 8).every((c) => c === 401) && limited === 4,
    codes.join(","),
  );
});

Deno.test("no key material ever leaves the server", async () => {
  const store = new FakeStore();
  const h = createHandler(deps(store));
  store.verifiers.set("a@x", { record: "r", alg: "a", ksf: "k" });
  const start = await (await post(h, "/login/start", { user: "a@x", ke1: [1] }, "5.5.5.5")).json();
  const fin = await (await post(h, "/login/finish", { flow: start.flow, ke3: [1, 2] }, "5.5.5.5")).json();
  const keys = Object.keys(fin);
  ok("finish returns only ok", res(keys.length === 1 && keys[0] === "ok"), keys.join(","));
  ok("start returns only flow+msg", res(Object.keys(start).sort().join(",") === "flow,msg"));
});

Deno.test("server restart loses nothing that matters", async () => {
  const store = new FakeStore();
  store.verifiers.set("a@x", { record: "r", alg: "a", ksf: "k" });
  const h1 = createHandler(deps(store));
  const start = await (await post(h1, "/login/start", { user: "a@x", ke1: [1] }, "6.6.6.6")).json();
  const h2 = createHandler(deps(store));   // إعادة تشغيل: كائن جديد، نفس التخزين
  const fin = await post(h2, "/login/finish", { flow: start.flow, ke3: [1, 2] }, "6.6.6.6");
  ok("handshake completes on a fresh instance", res(fin.status === 200), `status=${fin.status}`);
});

Deno.test("summary", () => {
  console.log(`\n${pass}/${pass + fail} checks passed`);
  if (fail > 0) throw new Error(`${fail} checks failed`);
});
