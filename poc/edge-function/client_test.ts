// Test client for the OPAQUE Edge Function PoC.
//
// It plays the role of the Flutter app: it holds the *client* half of the wasm
// module (separate instance = separate memory), speaks only OPAQUE protocol
// bytes over HTTP, and never sends the master key or the KEK anywhere.
//
// Run: deno run -A poc/edge-function/client_test.ts http://127.0.0.1:9000 1500

const BASE = (Deno.args[0] ?? "http://127.0.0.1:9000").replace(/\/$/, "");
const FLOW_TTL_MS = Number(Deno.args[1] ?? "1500");
const WASM = Deno.args[2] ??
  new URL("../opaque-wasm/target/wasm32-unknown-unknown/release/opaque_wasm.wasm", import.meta.url);

const USER = "user_0123456789abcdef";
const PASSWORD = "correct horse battery staple 2027!";
const MK = Array.from({ length: 32 }, (_, i) => (i * 7 + 3) & 0xff);

let failures = 0;
let checks = 0;
function check(name: string, cond: boolean, extra = "") {
  checks++;
  if (!cond) failures++;
  console.log(`${cond ? "PASS" : "FAIL"}  ${name}${extra ? "  — " + extra : ""}`);
}

const sentBodies: Record<string, unknown>[] = [];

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
  const enc = new TextEncoder();
  const dec = new TextDecoder();
  return (req: Record<string, unknown>) => {
    const payload = enc.encode(JSON.stringify(req));
    const inPtr = inst.exports.poc_alloc(payload.length);
    new Uint8Array(inst.exports.memory.buffer, inPtr, payload.length).set(payload);
    const packed = inst.exports.poc_handle(inPtr, payload.length);
    inst.exports.poc_dealloc(inPtr, payload.length);
    const outPtr = Number(packed >> 32n);
    const outLen = Number(packed & 0xffffffffn);
    const text = dec.decode(new Uint8Array(inst.exports.memory.buffer, outPtr, outLen));
    inst.exports.poc_dealloc(outPtr, outLen);
    return JSON.parse(text);
  };
}

async function post(path: string, body: Record<string, unknown>, track = true) {
  if (track) sentBodies.push(body);
  const r = await fetch(`${BASE}/opaque${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  const text = await r.text();
  let data: Record<string, unknown> = {};
  try {
    data = JSON.parse(text);
  } catch {
    data = { raw: text };
  }
  return { status: r.status, data };
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// ---------------------------------------------------------------------------
// Main scenario
// ---------------------------------------------------------------------------

const c = await newModule(); // device 1 (phone)
console.log(`base=${BASE}\n`);

// health
{
  const r = await fetch(`${BASE}/opaque/health`);
  const d = await r.json();
  check("edge function reports a live wasm instance", d.ok === true && d.wasm === true, JSON.stringify(d));
}

// ---- registration -------------------------------------------------------
let exportKey: number[] = [];
let recordLen = 0;
{
  const start = c({ op: "c_reg_start", pwd: PASSWORD });
  const s1 = await post("/register/step1", { user: USER, msg: start.msg });
  check("registration step 1 accepted", s1.status === 200 && s1.data.ok === true);
  const fin = c({ op: "c_reg_finish", state: start.state, pwd: PASSWORD, msg: s1.data.msg });
  const s2 = await post("/register/step2", { user: USER, msg: fin.msg });
  recordLen = Number(s2.data.record_len ?? 0);
  check("registration step 2 stored a record", s2.status === 200 && recordLen === 192, `record=${recordLen}`);
  check("unknown user is rejected before any handshake", (await post("/login/step1", { user: "nobody", msg: [0, 0] })).status === 404);
}

// ---- happy-path login ---------------------------------------------------
let flow = "";
let exportFromLogin: number[] = [];
{
  const start = c({ op: "c_login_start", pwd: PASSWORD });
  const s1 = await post("/login/step1", { user: USER, msg: start.msg });
  check("login step 1 returns KE2 + flow id", s1.status === 200 && typeof s1.data.flow === "string");
  flow = String(s1.data.flow);
  const fin = c({ op: "c_login_finish", state: start.state, pwd: PASSWORD, msg: s1.data.msg });
  check("client accepts KE2 with the right password", fin.ok === true);
  exportFromLogin = fin.export;
  check("export key is 64 bytes", exportFromLogin.length === 64);
  const s2 = await post("/login/step2", { flow, msg: fin.msg });
  check("server verifies KE3 and issues a ticket", s2.status === 200 && typeof s2.data.ticket === "string");
}

// ---- replay of KE3 ------------------------------------------------------
{
  const reuse = await post("/login/step2", { flow, msg: [1, 2, 3] });
  check("replayed flow id is refused", reuse.status === 409, `status=${reuse.status}`);
}

// ---- wrong password -----------------------------------------------------
{
  const start = c({ op: "c_login_start", pwd: "correct horse battery staple 2026!" });
  const s1 = await post("/login/step1", { user: USER, msg: start.msg });
  const fin = c({ op: "c_login_finish", state: start.state, pwd: "wrong password", msg: s1.data.msg });
  check("wrong password yields no keys on the client", fin.ok === false);
  check("wrong password never produces an export key", fin.export === undefined);
}

// ---- abandoned flow (connection drops after KE1) ------------------------
{
  const start = c({ op: "c_login_start", pwd: PASSWORD });
  await post("/login/step1", { user: USER, msg: start.msg }); // dropped on purpose
  const retry = c({ op: "c_login_start", pwd: PASSWORD });
  const s1 = await post("/login/step1", { user: USER, msg: retry.msg });
  const fin = c({ op: "c_login_finish", state: retry.state, pwd: PASSWORD, msg: s1.data.msg });
  const s2 = await post("/login/step2", { flow: s1.data.flow, msg: fin.msg });
  check("a dropped flow does not poison the next login", s2.status === 200);
}

// ---- expired flow -------------------------------------------------------
{
  const start = c({ op: "c_login_start", pwd: PASSWORD });
  const s1 = await post("/login/step1", { user: USER, msg: start.msg });
  await sleep(FLOW_TTL_MS + 600);
  const s2 = await post("/login/step2", { flow: s1.data.flow, msg: [0] });
  check("expired flow is refused", s2.status === 409);
}

// ---- new device: same MK, data opens ------------------------------------
{
  const device2 = await newModule(); // phone after Format / new hardware
  const start = device2({ op: "c_login_start", pwd: PASSWORD });
  const s1 = await post("/login/step1", { user: USER, msg: start.msg });
  const fin = device2({ op: "c_login_finish", state: start.state, pwd: PASSWORD, msg: s1.data.msg });
  check("device 2 logs in with the password only", fin.ok === true);
  check("device 2 derives the identical export key", JSON.stringify(fin.export) === JSON.stringify(exportFromLogin));

  const wrapped = device2({ op: "wrap", key: fin.export, mk: MK });
  check("MK wraps into 76 bytes", Array.isArray(wrapped.blob) && wrapped.blob.length === 76);

  const device3 = await newModule(); // yet another fresh device
  const start3 = device3({ op: "c_login_start", pwd: PASSWORD });
  const s4 = await post("/login/step1", { user: USER, msg: start3.msg });
  const fin3 = device3({ op: "c_login_finish", state: start3.state, pwd: PASSWORD, msg: s4.data.msg });
  const unwrapped = device3({ op: "unwrap", key: fin3.export, blob: wrapped.blob });
  check("device 3 recovers the exact same MK", JSON.stringify(unwrapped.mk) === JSON.stringify(MK));

  const row = device3({ op: "seal", mk: unwrapped.mk, msg: [1, 2, 3, 4, 5], aad: USER });
  const opened = device3({ op: "open", mk: unwrapped.mk, blob: row.blob, aad: USER });
  check("encrypted data row decrypts with the recovered MK", JSON.stringify(opened.msg) === JSON.stringify([1, 2, 3, 4, 5]));
  const wrongAad = device3({ op: "open", mk: unwrapped.mk, blob: row.blob, aad: "other_user" });
  check("the same row does not open under a different user_id (AAD bound)", wrongAad.ok === false);
}

// ---- session endpoint ---------------------------------------------------
{
  const bogus = await post("/session", { ticket: "not-a-ticket", email: "x@example.invalid" });
  check("unknown ticket is refused", bogus.status === 409);

  const start = c({ op: "c_login_start", pwd: PASSWORD });
  const s1 = await post("/login/step1", { user: USER, msg: start.msg });
  const fin = c({ op: "c_login_finish", state: start.state, pwd: PASSWORD, msg: s1.data.msg });
  const s2 = await post("/login/step2", { flow: s1.data.flow, msg: fin.msg });
  const ticket = String(s2.data.ticket);
  const issued = await post("/session", { ticket, email: "poc@example.invalid" });
  check(
    "session issuance fails closed without a service-role key",
    issued.status === 501,
    `status=${issued.status} body=${JSON.stringify(issued.data)}`,
  );
  const again = await post("/session", { ticket, email: "poc@example.invalid" });
  check("a ticket cannot be reused", again.status === 409);
}

// ---- nothing secret on the wire ----------------------------------------
{
  const allowed = new Set(["user", "msg", "flow", "ticket", "email"]);
  const stray = sentBodies.flatMap((b) => Object.keys(b)).filter((k) => !allowed.has(k));
  check("every request body carries protocol bytes only", stray.length === 0, [...new Set(stray)].join(","));
  const json = JSON.stringify(sentBodies);
  const mkHex = MK.map((b) => b.toString(16).padStart(2, "0")).join("");
  check("the master key never appears in any request", !json.includes(mkHex));
  check("no export key field is ever sent", !json.includes('"export"'));
}

console.log(`\n${failures === 0 ? "ALL PASS" : "FAILURES"}: ${checks - failures}/${checks}`);
Deno.exit(failures === 0 ? 0 : 1);
