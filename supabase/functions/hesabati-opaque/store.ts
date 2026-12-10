// مخزن دائم لدالة OPAQUE — Postgres عبر Supabase.
// لا يخزّن أي هوية بنص واضح: كل معرّف مستخدم يُخزَّن كبصمة HMAC-SHA256 مع سرّ.
// ولا يخزّن أي مفتاح عميل (MK/KEK) — فقط سجل OPAQUE (مُثبِّت خادمي) وتدفقات.

// deno-lint-ignore-file no-explicit-any
import postgres from "npm:postgres@3.4.5";

export type Sql = ReturnType<typeof postgres>;

export type Verifier = { record: string; alg: string; ksf: string };
export type Flow = { user: string; ke1: string; seed: string };

export interface Store {
  getVerifier(user: string): Promise<Verifier | null>;
  /** بحث بالمعرّف المبحوظ مباشرةً (يُعاد من `consumeFlow`). */
  getVerifierByKey(userKey: string): Promise<Verifier | null>;
  putVerifier(user: string, v: Verifier): Promise<void>;
  getWrap(kind: string, userHint: string): Promise<unknown | null>;
  insertFlow(f: Flow & { id: string; exp: number }): Promise<void>;
  consumeFlow(id: string, now: number): Promise<Flow | null>;
  bumpAttempt(bucket: string, now: number): Promise<number>;
  createSession?(s: { hash: string; userKey: string; exp: number }): Promise<void>;
  getSession?(hash: string): Promise<{ userKey: string; exp: number; revokedAt: number | null } | null>;
  touchSession?(hash: string, now: number): Promise<void>;
  revokeSession?(hash: string, now: number): Promise<void>;
  putWrapBlob?(userKey: string, blob: string): Promise<void>;
  getWrapBlob?(userKey: string): Promise<string | null>;
}

const enc = new TextEncoder();

/** بصمة ثابتة غير قابلة للعكس — تمنع ظهور معرّفات المستخدمين في القاعدة. */
export async function fingerprint(secret: string, value: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    enc.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(value));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function createSql(databaseUrl: string): Sql {
  return postgres(databaseUrl, { max: 4, prepare: false, idle_timeout: 20 });
}

export function createStore(sql: Sql, pepper: string): Store {
  // نفس المعرّف يُستخدم في القاعدة وفي بروتوكول OPAQUE: لا يظهر اسم المستخدم أبداً.
  const key = async (user: string) => fingerprint(pepper, `opaque|${user}`);
  const bucket = async (raw: string) => fingerprint(pepper, `bucket|${raw}`);

  return {
    async getVerifier(user) {
      return this.getVerifierByKey(await key(user));
    },

    async getVerifierByKey(userKey) {
      const rows = await sql`
        select record, alg, ksf from hesabati_opaque_verifiers where user_key = ${userKey} limit 1`;
      if (rows.length === 0) return null;
      const r = rows[0] as unknown as { record: string; alg: string; ksf: string };
      return { record: r.record, alg: r.alg, ksf: r.ksf };
    },

    async putVerifier(user, v) {
      const k = await key(user);
      await sql`
        insert into hesabati_opaque_verifiers (user_key, record, alg, ksf, updated_at)
        values (${k}, ${v.record}, ${v.alg}, ${v.ksf}, now())
        on conflict (user_key) do update
          set record = excluded.record, alg = excluded.alg, ksf = excluded.ksf, updated_at = now()`;
    },

    // لا نستخدم أغلفة MK على الخادم إطلاقاً — الغلاف عميل-جانب بالكامل.
    getWrap() {
      return Promise.resolve(null);
    },

    async insertFlow(f) {
      const k = await key(f.user);
      await sql`
        insert into hesabati_opaque_flows (id, user_key, ke1, seed, exp)
        values (${f.id}, ${k}, ${f.ke1}, ${f.seed}, to_timestamp(${f.exp}::double precision / 1000))`;
    },

    async consumeFlow(id, now) {
      // استهلاك ذرّي: صف واحد فقط يُحدَّث، ولا يُعاد استخدام التدفق أبداً.
      const rows = await sql`
        update hesabati_opaque_flows set used_at = now()
        where id = ${id} and used_at is null
          and exp > to_timestamp(${now}::double precision / 1000)
        returning user_key, ke1, seed`;
      if (rows.length === 0) return null;
      const r = rows[0] as unknown as { user_key: string; ke1: string; seed: string };
      return { user: r.user_key, ke1: r.ke1, seed: r.seed };
    },

    async bumpAttempt(raw, now) {
      const b = await bucket(raw);
      const rows = await sql`
        insert into hesabati_opaque_attempts (bucket, n, window_start)
        values (${b}, 1, to_timestamp(${now}::double precision / 1000))
        on conflict (bucket) do update set
          n = case when hesabati_opaque_attempts.window_start < to_timestamp(${now}::double precision / 1000) - interval '10 minutes'
                   then 1 else hesabati_opaque_attempts.n + 1 end,
          window_start = case when hesabati_opaque_attempts.window_start < to_timestamp(${now}::double precision / 1000) - interval '10 minutes'
                   then to_timestamp(${now}::double precision / 1000) else hesabati_opaque_attempts.window_start end
        returning n`;
      return (rows[0] as unknown as { n: number }).n;
    },

    // ── الجلسات: تُخزَّن بصمة الرمز فقط، ولا مفتاح ولا بيانات مالية ──────────
    async createSession(s: { hash: string; userKey: string; exp: number }) {
      await sql`
        insert into hesabati_opaque_sessions (token_hash, user_key, exp, created_at, last_seen)
        values (${s.hash}, ${s.userKey}, to_timestamp(${s.exp}::double precision / 1000), now(), now())
        on conflict (token_hash) do nothing`;
    },

    async getSession(hash: string) {
      const rows = await sql`
        select user_key,
               (extract(epoch from exp) * 1000)::bigint as exp_ms,
               case when revoked_at is null then null
                    else (extract(epoch from revoked_at) * 1000)::bigint end as rev_ms
        from hesabati_opaque_sessions
        where token_hash = ${hash}
        limit 1`;
      if (rows.length === 0) return null;
      const r = rows[0] as unknown as { user_key: string; exp_ms: string; rev_ms: string | null };
      return {
        userKey: r.user_key,
        exp: Number(r.exp_ms),
        revokedAt: r.rev_ms === null ? null : Number(r.rev_ms),
      };
    },

    async touchSession(hash: string) {
      await sql`update hesabati_opaque_sessions set last_seen = now() where token_hash = ${hash}`;
    },

    // ── أغلفة MK: تُخزَّن كما هي (مغلقة). الخادم لا يستطيع فتحها ────────────
    async putWrapBlob(userKey: string, blob: string) {
      await sql`
        insert into hesabati_opaque_wraps (user_key, blob, created_at, updated_at)
        values (${userKey}, ${blob}, now(), now())
        on conflict (user_key) do update set blob = excluded.blob, updated_at = now()`;
    },

    async getWrapBlob(userKey: string) {
      const rows = await sql`select blob from hesabati_opaque_wraps where user_key = ${userKey} limit 1`;
      if (rows.length === 0) return null;
      return String((rows[0] as unknown as { blob: string }).blob);
    },

    async revokeSession(hash: string) {
      await sql`
        update hesabati_opaque_sessions
        set revoked_at = coalesce(revoked_at, now())
        where token_hash = ${hash}`;
    },
  };
}
