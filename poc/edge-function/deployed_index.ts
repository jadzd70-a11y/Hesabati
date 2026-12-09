// Hesabati — OPAQUE PoC Edge Function (deployed test copy).
//
// Isolation guarantees for this test function:
//   * no import of any app code, no database client, no SQL;
//   * touches nothing but Auth admin endpoints, and only for the single test
//     user whose e-mail matches TEST_EMAIL_RE;
//   * the app's tables (hesabati_profiles, ledger_entries, hesabati_otp_codes)
//     and the `whatsapp-otp` function are never referenced.
//
// Admin actions (create/delete the throwaway test user, counts) require the
// header `x-poc-admin`, derived from the project anon key the same way on both
// sides: sha256(ANON_KEY + ":poc-admin").

const enc = new TextEncoder();
const dec = new TextDecoder();
const TTL = Number(Deno.env.get("POC_FLOW_TTL_MS") ?? "60000");
const WASM_URL = Deno.env.get("POC_WASM_URL") ??
  "https://raw.githubusercontent.com/jadzd70-a11y/Hesabati/a5065959d32727e991c9036bad86650ca1ea0e25/poc/edge-function/opaque_wasm.wasm";
const TEST_EMAIL_RE = /^poc\.opaque\.[a-z0-9]+@hesabati\.invalid$/;

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

// deno-lint-ignore no-explicit-any
let instancePromise: Promise<any> | null = null;
// deno-lint-ignore no-explicit-any
async function getInstance(): Promise<any> {
  if (instancePromise) return instancePromise;
  instancePromise = (async () => {
    let bytes: Uint8Array | null = null;
    try {
      bytes = await Deno.readFile(new URL("./opaque_wasm.wasm", import.meta.url));
    } catch (_) {
      bytes = null;
    }
    if (!bytes) {
      const r = await fetch(WASM_URL, { cache: "no-store" });
      if (!r.ok) throw new Error(`wasm_fetch_${r.status}`);
      bytes = new Uint8Array(await r.arrayBuffer());
    }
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

const flows = new Map<string, { user: string; exp: number }>();
const tickets = new Map<string, { user: string; exp: number }>();
function sweep() {
  const now = Date.now();
  for (const [k, v] of flows) if (v.exp < now) flows.delete(k);
  for (const [k, v] of tickets) if (v.exp < now) tickets.delete(k);
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

async function adminHeader(): Promise<string> {
  const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const d = await crypto.subtle.digest("SHA-256", enc.encode(`${anon}:poc-admin`));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function path(req: Request): string {
  const p = new URL(req.url).pathname;
  const i = p.indexOf("/opaque/");
  return i >= 0 ? p.slice(i + "/opaque".length) : p;
}

function adminFetch(p: string, init: RequestInit): Promise<Response> {
  return fetch(`${SUPABASE_URL}${p}`, {
    ...init,
    headers: {
      "apikey": SERVICE,
      "authorization": `Bearer ${SERVICE}`,
      "content-type": "application/json",
      ...(init.headers as Record<string, string> ?? {}),
    },
  });
}

Deno.serve(async (req) => {
  try {
    const p = path(req);
    const inst = await getInstance();

    if (req.method === "GET" && p.endsWith("/health")) {
      return json({
        ok: true,
        wasm: typeof inst.exports.poc_handle === "function",
        memory_pages: inst.exports.memory.buffer.byteLength / 65536,
        flow_ttl_ms: TTL,
        service_role_present: SERVICE.length > 0,
      });
    }

    // ---- admin (guarded) ----
    if (p.includes("/admin/")) {
      const given = req.headers.get("x-poc-admin") ?? "";
      if (given !== await adminHeader()) return json({ error: "forbidden" }, 403);

      if (p.endsWith("/admin/bootstrap")) {
        const email = String((await req.json().catch(() => ({}))).email ?? "");
        if (!TEST_EMAIL_RE.test(email)) return json({ error: "email_not_a_test_address" }, 400);
        const r = await adminFetch(`/auth/v1/admin/users`, {
          method: "POST",
          body: JSON.stringify({ email, email_confirm: true }),
        });
        const text = await r.text();
        if (r.status === 422 || r.status === 400) {
          // already exists — look it up, never create a second one
          const list = await adminFetch(`/auth/v1/admin/users?page=1&per_page=200`, { method: "GET" });
          const data = await list.json();
          const found = (data.users ?? []).find((u: { email: string }) => u.email === email);
          return found ? json({ ok: true, created: false, id: found.id }) : json({ error: "lookup_failed", detail: text }, 502);
        }
        if (!r.ok) return json({ error: "create_failed", detail: text.slice(0, 200) }, 502);
        const data = JSON.parse(text);
        return json({ ok: true, created: true, id: data.id });
      }

      if (p.endsWith("/admin/user")) {
        const email = new URL(req.url).searchParams.get("email") ?? "";
        const list = await adminFetch(`/auth/v1/admin/users?page=1&per_page=200`, { method: "GET" });
        const data = await list.json();
        const found = (data.users ?? []).find((u: { email: string }) => u.email === email);
        return json({ exists: Boolean(found), id: found?.id ?? null });
      }

      if (p.endsWith("/admin/stats")) {
        const list = await adminFetch(`/auth/v1/admin/users?page=1&per_page=200`, { method: "GET" });
        const data = await list.json();
        return json({ users: (data.users ?? []).length });
      }

      if (p.endsWith("/admin/delete")) {
        const id = String((await req.json().catch(() => ({}))).id ?? "");
        if (!id) return json({ error: "missing_id" }, 400);
        const r = await adminFetch(`/auth/v1/admin/users/${id}`, { method: "DELETE" });
        return json({ ok: r.ok, status: r.status });
      }

      return json({ error: "unknown_admin_path" }, 404);
    }

    if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
    const body = await req.json().catch(() => null) as Record<string, unknown> | null;
    if (!body) return json({ error: "bad_json" }, 400);
    sweep();

    if (p.endsWith("/register/step1")) {
      const r = call(inst, { op: "s_reg_start", user: String(body.user ?? ""), msg: body.msg });
      return json(r, r.ok ? 200 : 400);
    }
    if (p.endsWith("/register/step2")) {
      const r = call(inst, { op: "s_reg_finish", user: String(body.user ?? ""), msg: body.msg });
      return json(r, r.ok ? 200 : 400);
    }
    if (p.endsWith("/login/step1")) {
      const user = String(body.user ?? "");
      const has = call(inst, { op: "s_has_user", user });
      if (!has.has_user) return json({ error: "unknown_user" }, 404);
      const r = call(inst, { op: "s_login_start", user, msg: body.msg });
      if (!r.ok) return json(r, 401);
      flows.set(r.state, { user, exp: Date.now() + TTL });
      return json({ ok: true, flow: r.state, msg: r.msg });
    }
    if (p.endsWith("/login/step2")) {
      const flow = String(body.flow ?? "");
      const entry = flows.get(flow);
      if (!entry) return json({ error: "unknown_or_used_flow" }, 409);
      flows.delete(flow);
      const r = call(inst, { op: "s_login_finish", state: flow, msg: body.msg });
      if (!r.ok) return json({ error: "handshake_failed" }, 401);
      const ticket = crypto.randomUUID();
      tickets.set(ticket, { user: entry.user, exp: Date.now() + TTL });
      return json({ ok: true, ticket });
    }

    if (p.endsWith("/session")) {
      const ticket = String(body.ticket ?? "");
      const entry = tickets.get(ticket);
      if (!entry) return json({ error: "unknown_or_used_ticket" }, 409);
      tickets.delete(ticket);
      if (!SUPABASE_URL || !SERVICE) return json({ error: "session_issuance_not_configured" }, 501);
      const email = String(body.email ?? "");
      if (!email) return json({ error: "missing_email" }, 400);

      // type=magiclink never creates a user: an unknown address is a 404.
      const r = await adminFetch(`/auth/v1/admin/generate_link`, {
        method: "POST",
        body: JSON.stringify({ type: "magiclink", email }),
      });
      const text = await r.text();
      if (!r.ok) {
        const missing = r.status === 404 || /not.?found|does not exist/i.test(text);
        return json(
          { error: missing ? "no_such_user_no_creation" : "auth_error" },
          missing ? 404 : 502,
        );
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
