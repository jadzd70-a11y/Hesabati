// Independent tests for the durable (seeded) server operations:
//   s_login_start_seeded  /  s_login_finish_seeded
// Runs the wasm module directly — no HTTP, no database, no app code.
//
// deno run -A poc/opaque-wasm/test/seeded_test.ts

const WASM = Deno.args[0] ??
  new URL("../target/wasm32-unknown-unknown/release/opaque_wasm.wasm", import.meta.url);

const USER = "seeded_user_0001";
const PASSWORD = "independent test password 2026!";
const SEED = Array.from({ length: 32 }, (_, i) => (i * 11 + 5) & 0xff);
const SEED_BAD = Array.from({ length: 32 }, (_, i) => (i * 13 + 7) & 0xff);

let checks = 0;
let failures = 0;
function check(name: string, cond: boolean, extra = "") {
  checks++;
  if (!cond) failures++;
  console.log(`${cond ? "PASS" : "FAIL"}  ${name}${extra ? "  - " + extra : ""}`);
}

// deno-lint-ignore no-explicit-any
async function newModule(): Promise<(req: Record<string, unknown>) => any> {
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

const bytes = (v: unknown) => Array.from(v as number[]);
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

// --- the server module keeps the registration record; the client is separate ---
const server = await newModule();
const client = await newModule();

// 1. register (needed to have a record to log in against)
const cReg = client({ op: "c_reg_start", pwd: PASSWORD });
check("registration: client start", cReg.ok === true && typeof cReg.state === "string");
const sReg = server({ op: "s_reg_start", user: USER, msg: bytes(cReg.msg) });
check("registration: server start returns the credential response", sReg.ok === true && (sReg.msg?.length ?? 0) > 0);
const cRegFin = client({ op: "c_reg_finish", state: cReg.state, pwd: PASSWORD, msg: bytes(sReg.msg) });
check("registration: client finish produces the upload", cRegFin.ok === true && (cRegFin.msg?.length ?? 0) > 0);
const sRegFin = server({ op: "s_reg_finish", user: USER, msg: bytes(cRegFin.msg) });
check("registration: server stores a 192-byte record", sRegFin.ok === true && sRegFin.record_len === 192);

// 2. KE2 is reproducible from (record, KE1, seed)
const cLogin = client({ op: "c_login_start", pwd: PASSWORD });
const ke1 = bytes(cLogin.msg);
const a1 = server({ op: "s_login_start_seeded", user: USER, seed: SEED, msg: ke1 });
const a2 = server({ op: "s_login_start_seeded", user: USER, seed: SEED, msg: ke1 });
check("seeded start succeeds", a1.ok === true && (a1.msg?.length ?? 0) > 0);
check("KE2 is byte-identical on rebuild (same record+KE1+seed)", same(a1.msg, a2.msg));
const a3 = server({ op: "s_login_start_seeded", user: USER, seed: SEED_BAD, msg: ke1 });
check("a different seed yields a *different* KE2", a3.ok === true && !same(a1.msg, a3.msg));

// 3. the client finishes the handshake against the rebuilt KE2 and derives export key #1
const cFin1 = client({ op: "c_login_finish", state: cLogin.state, pwd: PASSWORD, msg: bytes(a1.msg) });
check("client derives session + export key", cFin1.ok === true && (cFin1.export?.length ?? 0) === 64);

// 4. the server consumes KE3 with the *correct* seed and returns no key material
const sFin = server({ op: "s_login_finish_seeded", user: USER, seed: SEED, blob: ke1, msg: bytes(cFin1.msg) });
check("seeded finish accepts a valid KE3", sFin.ok === true);
check("response carries no export key", sFin.export === undefined);
check("response carries no session key", sFin.session === undefined);
check("response carries no MK", sFin.mk === undefined);
check("response carries no blob", sFin.blob === undefined);

// 5. wrong seed -> handshake rejected
const sFinBadSeed = server({ op: "s_login_finish_seeded", user: USER, seed: SEED_BAD, blob: ke1, msg: bytes(cFin1.msg) });
check("wrong seed is rejected", sFinBadSeed.ok === false);

// 6. corrupted KE3 -> rejected
const corrupted = bytes(cFin1.msg);
corrupted[10] = corrupted[10] ^ 0xff;
const sFinBad = server({ op: "s_login_finish_seeded", user: USER, seed: SEED, blob: ke1, msg: corrupted });
check("invalid KE3 is rejected", sFinBad.ok === false);

// 7. a second device rebuilds the same MK envelope: export key is stable
const cLogin2 = client({ op: "c_login_start", pwd: PASSWORD });
const s2 = server({ op: "s_login_start_seeded", user: USER, seed: SEED, msg: bytes(cLogin2.msg) });
const cFin2 = client({ op: "c_login_finish", state: cLogin2.state, pwd: PASSWORD, msg: bytes(s2.msg) });
check("export key identical across two logins", same(cFin1.export, cFin2.export));
const sFin2 = server({ op: "s_login_finish_seeded", user: USER, seed: SEED, blob: bytes(cLogin2.msg), msg: bytes(cFin2.msg) });
check("second login also accepted", sFin2.ok === true);

// 8. wrong password never completes the handshake
const cWrong = client({ op: "c_login_start", pwd: "wrong password" });
const sWrong = server({ op: "s_login_start_seeded", user: USER, seed: SEED, msg: bytes(cWrong.msg) });
const cWrongFin = client({ op: "c_login_finish", state: cWrong.state, pwd: "wrong password", msg: bytes(sWrong.msg) });
check("client cannot derive keys with a wrong password", cWrongFin.ok !== true || cWrongFin.export === undefined);
const wrongKe3 = cWrongFin.msg ? bytes(cWrongFin.msg) : [];
const sWrongFin = server({ op: "s_login_finish_seeded", user: USER, seed: SEED, blob: bytes(cWrong.msg), msg: wrongKe3 });
check("wrong password is rejected by the server", sWrongFin.ok === false);

console.log(`\n${checks - failures}/${checks} checks passed`);
if (failures > 0) Deno.exit(1);
