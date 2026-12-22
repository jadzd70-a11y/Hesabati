// Supabase Edge Function — OPAQUE (RFC 9807) proof of concept.
//
// This function is the *server* half of the protocol. It contains:
//   * the Rust OPAQUE core (same crate as poc/opaque-wasm) compiled to wasm,
//     instantiated inside the Edge Runtime;
//   * single-use, short-lived flow ids (anti-replay);
//   * a session-issuing endpoint that talks to Supabase Auth with the
//     service-role key **that only exists inside this function**, never in the
//     client and never in any request/response body.
//
// It performs no database access and stores nothing durable: the password
// record lives in the wasm instance's memory for the lifetime of the isolate.
// That is intentional for a PoC; the production design puts it in
// `credential_verifiers` behind RLS.

const enc = new TextEncoder();
const dec = new TextDecoder();

const FLOW_TTL_MS = Number(Deno.env.get("POC_FLOW_TTL_MS") ?? "60000");

// deno-lint-ignore no-explicit-any
let instancePromise: Promise<any> | null = null;

// deno-lint-ignore no-explicit-any
async function getInstance(): Promise<any> {
  if (instancePromise) return instancePromise;
  instancePromise = (async () => {
    let bytes: Uint8Array | null = null;
    // 1) co-located asset (local `edge-runtime` container, CI);
    try {
      bytes = await Deno.readFile(new URL("./opaque_wasm.wasm", import.meta.url));
    } catch (_) {
      bytes = null;
    }
    // 2) pinned remote asset (deployed function).
    if (!bytes) {
      const url = Deno.env.get("POC_WASM_URL");
      if (!url) throw new Error("wasm_unavailable");
      const r = await fetch(url, { cache: "no-store" });
      if (!r.ok) throw new Error(`wasm_fetch_${r.status}`);
      bytes = new Uint8Array(await r.arrayBuffer());
    }
    // deno-lint-ignore no-explicit-any
    let inst: any;
    const imports = {
      env: {
        host_random: (ptr: number, len: number) => {
          const view = new Uint8Array(inst.exports.memory.buffer, ptr, len);
          crypto.getRandomValues(view);
        },
      },
    };
    const { instance } = await WebAssembly.instantiate(bytes, imports);
    inst = instance;
    return inst;
  })();
  return instancePromise;
}

// deno-lint-ignore no-explicit-any
function call(inst: any, req: Record<string, unknown>): any {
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
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

/** flow id -> owner, expiry. Consumed exactly once. */
const flows = new Map<string, { user: string; exp: number }>();
/** single-use tickets that may be exchanged for a Supabase session */
const tickets = new Map<string, { user: string; exp: number }>();

function sweep() {
  const now = Date.now();
  for (const [k, v] of flows) if (v.exp < now) flows.delete(k);
  for (const [k, v] of tickets) if (v.exp < now) tickets.delete(k);
}

function path(req: Request): string {
  const p = new URL(req.url).pathname;
  const i = p.indexOf("/opaque/");
  return i >= 0 ? p.slice(i + "/opaque".length) : p;
}

Deno.serve(async (req) => {
  try {
    if (req.method === "GET" && path(req).endsWith("/health")) {
      const inst = await getInstance();
      return json({
        ok: true,
        wasm: typeof inst.exports.poc_handle === "function",
        memory_pages: inst.exports.memory.buffer.byteLength / 65536,
        flow_ttl_ms: FLOW_TTL_MS,
      });
    }
    if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

    const body = await req.json().catch(() => null) as Record<string, unknown> | null;
    if (!body) return json({ error: "bad_json" }, 400);

    const p = path(req);
    const inst = await getInstance();
    sweep();

    // ---- registration: two steps, client drives the protocol ----
    if (p.endsWith("/register/step1")) {
      const user = String(body.user ?? "");
      if (!user) return json({ error: "missing_user" }, 400);
      const r = call(inst, { op: "s_reg_start", user, msg: body.msg });
      return json(r, r.ok ? 200 : 400);
    }
    if (p.endsWith("/register/step2")) {
      const user = String(body.user ?? "");
      const r = call(inst, { op: "s_reg_finish", user, msg: body.msg });
      return json(r, r.ok ? 200 : 400);
    }

    // ---- login step 1: client KE1 -> server KE2 + flow id ----
    if (p.endsWith("/login/step1")) {
      const user = String(body.user ?? "");
      const has = call(inst, { op: "s_has_user", user });
      if (!has.has_user) return json({ error: "unknown_user" }, 404);
      const r = call(inst, { op: "s_login_start", user, msg: body.msg });
      if (!r.ok) return json(r, 401);
      flows.set(r.state, { user, exp: Date.now() + FLOW_TTL_MS });
      return json({ ok: true, flow: r.state, msg: r.msg });
    }

    // ---- login step 2: client KE3 -> single-use ticket ----
    if (p.endsWith("/login/step2")) {
      const flow = String(body.flow ?? "");
      const entry = flows.get(flow);
      if (!entry) return json({ error: "unknown_or_used_flow" }, 409);
      flows.delete(flow); // one shot, even if the exchange below fails
      const r = call(inst, { op: "s_login_finish", state: flow, msg: body.msg });
      if (!r.ok) return json({ error: "handshake_failed" }, 401);
      const ticket = crypto.randomUUID();
      tickets.set(ticket, { user: entry.user, exp: Date.now() + FLOW_TTL_MS });
      return json({ ok: true, ticket });
    }

    // ---- exchange a ticket for a real Supabase session ----
    // The service-role key never leaves this process.
    if (p.endsWith("/session")) {
      const ticket = String(body.ticket ?? "");
      const entry = tickets.get(ticket);
      if (!entry) return json({ error: "unknown_or_used_ticket" }, 409);
      tickets.delete(ticket);

      const url = Deno.env.get("SUPABASE_URL");
      const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
      if (!url || !service) {
        return json({ error: "session_issuance_not_configured" }, 501);
      }
      const email = String(body.email ?? "");
      if (!email) return json({ error: "missing_email" }, 400);

      // type=magiclink fails for an unknown address instead of creating one.
      const r = await fetch(`${url}/auth/v1/admin/generate_link`, {
        method: "POST",
        headers: {
          "apikey": service,
          "authorization": `Bearer ${service}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({ type: "magiclink", email }),
      });
      const text = await r.text();
      if (!r.ok) {
        const missing = r.status === 404 || /not.?found|does not exist/i.test(text);
        return json({ error: missing ? "no_such_user_no_creation" : "auth_error" }, missing ? 404 : 502);
      }
      const data = JSON.parse(text);
      if (!data.hashed_token) return json({ error: "no_token" }, 502);
      return json({ ok: true, type: "magiclink", token_hash: data.hashed_token });
    }

    return json({ error: "not_found", path: p }, 404);
  } catch (e) {
    return json({ error: "internal", detail: String(e) }, 500);
  }
});
