// Live test against the DEPLOYED OPAQUE PoC function in the real project.
// It never touches app tables or app code: only the temp test user, through the
// function's guarded admin endpoints, and Supabase Auth.
//
// Env: SUPABASE_URL, SUPABASE_ANON_KEY, FN_BASE (…/functions/v1/hesabati-poc-opaque)

const URL_BASE = Deno.env.get("SUPABASE_URL")!.replace(/\/$/, "");
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const FN = Deno.env.get("FN_BASE")!.replace(/\/$/, "");
const WASM = new URL("../opaque-wasm/target/wasm32-unknown-unknown/release/opaque_wasm.wasm", import.meta.url);

const TAG = Math.random().toString(36).slice(2, 8);
const TEST_EMAIL = `poc.opaque.${TAG}@hesabati.invalid`;
const MISSING_EMAIL = `poc.opaque.missing.${TAG}@hesabati.invalid`;
const PASSWORD = "correct horse battery staple 2027!";
const MK = Array.from({ length: 32 }, (_, i) => (i * 11 + 5) & 0xff);

let failures = 0, checks = 0;
function check(name: string, cond: boolean, extra = "") {
  checks++;
  if (!cond) failures++;
  console.log(`${cond ? "PASS" : "FAIL"}  ${name}${extra ? "  — " + extra : ""}`);
}

const enc = new TextEncoder();
async function adminToken(): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", enc.encode(`${ANON}:poc-admin`));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
const ADMIN = "ffe32c64741183b048eb758bcc9f9db3eba03f8bb8ec53c4078db819c7011e41"; // test-only gate

// deno-lint-ignore no-explicit-any
async function newModule(): Promise<any> {
  const bytes = await Deno.readFile(WASM);
  // deno-lint-ignore no-explicit-any
  let inst: any;
  const { instance } = await WebAssembly.instantiate(bytes, {
    env: {
      host_random: (ptr: number, len: number) => {
        crypto.getRandomValues(new Uint8Array(inst.exports.memory.buffer, ptr, len));
      },
    },
  });
  inst = instance;
  return (req: Record<string, unknown>) => {
    const payload = enc.encode(JSON.stringify(req));
    const inPtr = inst.exports.poc_alloc(payload.length);
    new Uint8Array(inst.exports.memory.buffer, inPtr, payload.length).set(payload);
    const packed = inst.exports.poc_handle(inPtr, payload.length);
    inst.exports.poc_dealloc(inPtr, payload.length);
    const outPtr = Number(packed >> 32n);
    const outLen = Number(packed & 0xffffffffn);
    const text = new TextDecoder().decode(new Uint8Array(inst.exports.memory.buffer, outPtr, outLen));
    inst.exports.poc_dealloc(outPtr, outLen);
    return JSON.parse(text);
  };
}

async function post(path: string, body: Record<string, unknown>, admin = false) {
  const r = await fetch(`${FN}/opaque${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...(admin ? { "x-poc-admin": ADMIN } : {}) },
    body: JSON.stringify(body),
  });
  let data: Record<string, unknown> = {};
  try { data = await r.json(); } catch { data = {}; }
  return { status: r.status, data };
}
async function get(path: string, admin = false) {
  const r = await fetch(`${FN}/opaque${path}`, { headers: admin ? { "x-poc-admin": ADMIN } : {} });
  let data: Record<string, unknown> = {};
  try { data = await r.json(); } catch { data = {}; }
  return { status: r.status, data };
}

// --------------------------------------------------------------------------
console.log(`function=${FN}\ntest user=${TEST_EMAIL}\n`);

const health = await get("/health");
check("deployed function serves a live wasm instance", health.data.ok === true && health.data.wasm === true, JSON.stringify(health.data));
check("service_role is present inside the function only", health.data.service_role_present === true);

check("admin endpoints refuse calls without the derived header", (await get("/admin/stats")).status === 403);

const before = await get("/admin/stats", true);
const usersBefore = Number(before.data.users ?? -1);
check("can read the auth user count (before)", usersBefore >= 1, `users=${usersBefore}`);

const boot = await post("/admin/bootstrap", { email: TEST_EMAIL }, true);
check("temporary test user exists (created now or before)", boot.status === 200 && Boolean(boot.data.id), JSON.stringify(boot.data));
const testUserId = String(boot.data.id ?? "");
check("test user id is a uuid", /^[0-9a-f-]{36}$/.test(testUserId));

const afterBoot = await get("/admin/stats", true);
check("bootstrap created exactly one user", Number(afterBoot.data.users) === usersBefore + (boot.data.created ? 1 : 0), `${usersBefore} → ${afterBoot.data.users}`);

// ---- OPAQUE login inside the deployed function ---------------------------
const c = await newModule();
{
  const s = c({ op: "c_reg_start", pwd: PASSWORD });
  const r1 = await post("/register/step1", { user: testUserId, msg: s.msg });
  check("register step 1 accepted by the deployed function", r1.status === 200);
  const f = c({ op: "c_reg_finish", state: s.state, pwd: PASSWORD, msg: r1.data.msg });
  const r2 = await post("/register/step2", { user: testUserId, msg: f.msg });
  check("register step 2 stored a 192-byte record", r2.status === 200 && Number(r2.data.record_len) === 192);
}

let ticket = "";
let export1: number[] = [];
{
  const s = c({ op: "c_login_start", pwd: PASSWORD });
  const r1 = await post("/login/step1", { user: testUserId, msg: s.msg });
  check("login step 1 → KE2 + flow", r1.status === 200 && typeof r1.data.flow === "string");
  const f = c({ op: "c_login_finish", state: s.state, pwd: PASSWORD, msg: r1.data.msg });
  export1 = f.export;
  const r2 = await post("/login/step2", { flow: r1.data.flow, msg: f.msg });
  check("login step 2 → single-use ticket", r2.status === 200 && typeof r2.data.ticket === "string");
  ticket = String(r2.data.ticket);
  check("replaying the same flow is refused", (await post("/login/step2", { flow: r1.data.flow, msg: [1] })).status === 409);
}

// ---- real Supabase session ----------------------------------------------
{
  const iss = await post("/session", { ticket, email: TEST_EMAIL });
  check("session endpoint returns a magiclink token_hash", iss.status === 200 && typeof iss.data.token_hash === "string", JSON.stringify(iss.data).slice(0, 120));
  check("a ticket cannot be reused", (await post("/session", { ticket, email: TEST_EMAIL })).status === 409);

  const tokenHash = String(iss.data.token_hash);
  let v!: Response, session: Record<string, any> = {}, usedType = "";
  for (const t of ["magiclink", "email", "email_otp", "signup"]) {
    v = await fetch(`${URL_BASE}/auth/v1/verify`, {
      method: "POST",
      headers: { "apikey": ANON, "content-type": "application/json" },
      body: JSON.stringify({ type: t, token_hash: tokenHash }),
    });
    session = await v.json().catch(() => ({}));
    usedType = t;
    if (v.status === 200 && typeof session?.access_token === "string") break;
  }
  const ok = v.status === 200 && typeof session?.access_token === "string";
  check("token_hash exchanges for a real Supabase session", ok, `type=${usedType} status=${v.status} ${JSON.stringify(session).slice(0, 120)}`);
  let payload: Record<string, unknown> = {};
  if (ok) {
    const part = session.access_token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    payload = JSON.parse(new TextDecoder().decode(
      Uint8Array.from(atob(part.padEnd(Math.ceil(part.length / 4) * 4, "=")), (ch) => ch.charCodeAt(0)),
    ));
  }
  check("session belongs to the SAME user_id as the test account", payload.sub === testUserId, `${payload.sub} vs ${testUserId}`);
  check("session role is the normal authenticated role", payload.role === "authenticated");
}

// ---- no auto-creation for unknown / unlinked addresses -------------------
{
  const s = c({ op: "c_login_start", pwd: PASSWORD });
  const r1 = await post("/login/step1", { user: testUserId, msg: s.msg });
  const f = c({ op: "c_login_finish", state: s.state, pwd: PASSWORD, msg: r1.data.msg });
  const r2 = await post("/login/step2", { flow: r1.data.flow, msg: f.msg });
  const t = String(r2.data.ticket);

  const missing = await post("/session", { ticket: t, email: MISSING_EMAIL });
  check("an address with no account is refused (no creation)", missing.status === 404, `status=${missing.status} ${JSON.stringify(missing.data)}`);

  const look = await get(`/admin/user?email=${encodeURIComponent(MISSING_EMAIL)}`, true);
  check("that address still has no user afterwards", look.data.exists === false);

  const stats = await get("/admin/stats", true);
  check("auth user count did not increase", Number(stats.data.users) === Number(afterBoot.data.users), `${afterBoot.data.users} → ${stats.data.users}`);
}

// ---- new device, same MK ------------------------------------------------
{
  const d2 = await newModule();
  const s = d2({ op: "c_login_start", pwd: PASSWORD });
  const r1 = await post("/login/step1", { user: testUserId, msg: s.msg });
  const f = d2({ op: "c_login_finish", state: s.state, pwd: PASSWORD, msg: r1.data.msg });
  check("a second device logs in with the password only", f.ok === true);
  check("it derives the identical export key", JSON.stringify(f.export) === JSON.stringify(export1));
  const wrapped = d2({ op: "wrap", key: f.export, mk: MK });
  const d3 = await newModule();
  const s3 = d3({ op: "c_login_start", pwd: PASSWORD });
  const r3 = await post("/login/step1", { user: testUserId, msg: s3.msg });
  const f3 = d3({ op: "c_login_finish", state: s3.state, pwd: PASSWORD, msg: r3.data.msg });
  const un = d3({ op: "unwrap", key: f3.export, blob: wrapped.blob });
  check("a third device recovers the exact same MK", JSON.stringify(un.mk) === JSON.stringify(MK));
}

const finalStats = await get("/admin/stats", true);
console.log(`\nauth users now: ${finalStats.data.users}`);
console.log(`${failures === 0 ? "ALL PASS" : "FAILURES"}: ${checks - failures}/${checks}`);
console.log(`TEST_USER_ID=${testUserId}`);
console.log(`TEST_USER_EMAIL=${TEST_EMAIL}`);
Deno.exit(failures === 0 ? 0 : 1);
