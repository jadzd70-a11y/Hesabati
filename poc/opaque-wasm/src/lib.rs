//! Hesabati — OPAQUE (RFC 9807) protocol core, compiled to `wasm32-unknown-unknown`.
//!
//! The **same** module is used by the server side (inside the Supabase Edge
//! Function) and by the client side (the test client that stands in for the
//! Flutter app). Nothing but protocol bytes ever crosses the HTTP boundary.
//!
//! ABI (deliberately tiny, no wasm-bindgen):
//!   `poc_alloc(len) -> ptr`        allocate a request buffer
//!   `poc_dealloc(ptr, len)`        release it
//!   `poc_handle(ptr, len) -> u64`  returns `(out_ptr << 32) | out_len`
//! Requests and responses are UTF-8 JSON; byte strings are JSON arrays.
//!
//! Entropy comes from the host through the `env.host_random` import, because a
//! `wasm32-unknown-unknown` module has no operating system to ask.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use opaque_ke::argon2::Argon2;
use opaque_ke::ciphersuite::CipherSuite;
use opaque_ke::{
    ClientLogin, ClientLoginFinishParameters, ClientLoginStartResult, ClientRegistration,
    ClientRegistrationFinishParameters, ClientRegistrationStartResult, CredentialFinalization,
    CredentialRequest, CredentialResponse, RegistrationRequest, RegistrationResponse,
    RegistrationUpload, ServerLogin, ServerLoginParameters, ServerLoginStartResult,
    ServerRegistration, ServerSetup,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

// ---------------------------------------------------------------------------
// Entropy
// ---------------------------------------------------------------------------

#[cfg(target_arch = "wasm32")]
extern "C" {
    /// Fills `len` bytes at `ptr` with cryptographically secure randomness.
    fn host_random(ptr: *mut u8, len: usize);
}

#[cfg(not(target_arch = "wasm32"))]
extern "C" {
    fn host_random(_ptr: *mut u8, _len: usize);
}

pub struct HostRng;

impl opaque_ke::rand::RngCore for HostRng {
    fn next_u32(&mut self) -> u32 {
        let mut b = [0u8; 4];
        self.fill_bytes(&mut b);
        u32::from_le_bytes(b)
    }
    fn next_u64(&mut self) -> u64 {
        let mut b = [0u8; 8];
        self.fill_bytes(&mut b);
        u64::from_le_bytes(b)
    }
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        #[cfg(target_arch = "wasm32")]
        unsafe {
            host_random(dest.as_mut_ptr(), dest.len())
        };
        #[cfg(not(target_arch = "wasm32"))]
        {
            let _ = dest;
            unreachable!("this module only runs inside a wasm host");
        }
    }
    fn try_fill_bytes(&mut self, dest: &mut [u8]) -> Result<(), opaque_ke::rand::Error> {
        self.fill_bytes(dest);
        Ok(())
    }
}

impl opaque_ke::rand::CryptoRng for HostRng {}

// Any transitive dependency that asks `getrandom` for entropy is routed to the
// same host import, so there is exactly one source of randomness.
#[cfg(target_arch = "wasm32")]
fn host_getrandom(buf: &mut [u8]) -> Result<(), getrandom::Error> {
    unsafe { host_random(buf.as_mut_ptr(), buf.len()) };
    Ok(())
}

#[cfg(target_arch = "wasm32")]
getrandom::register_custom_getrandom!(host_getrandom);

fn rng() -> HostRng {
    HostRng
}

// ---------------------------------------------------------------------------
// Deterministic RNG (Phase 3): `opaque-ke` cannot serialize `ServerLogin`
// state, and an Edge Function has no durable memory. So the state is made
// *reproducible* instead: the server picks a 32-byte seed, stores it in
// `opaque_flows` together with the client's KE1, and any later invocation can
// rebuild a bit-identical state from (record, ke1, seed). SHA-256 counter mode
// gives a stable keystream; the seed is generated from host entropy, so the
// output is still unpredictable to an attacker who does not hold the seed.
// ---------------------------------------------------------------------------
struct SeededRng {
    key: [u8; 32],
    ctr: u64,
}

fn seeded_rng(seed: &[u8]) -> SeededRng {
    let mut key = [0u8; 32];
    let mut hasher = Sha256::new();
    hasher.update(b"hesabati/opaque/seeded-rng/v1");
    hasher.update(seed);
    key.copy_from_slice(&hasher.finalize());
    SeededRng { key, ctr: 0 }
}

impl opaque_ke::rand::RngCore for SeededRng {
    fn next_u32(&mut self) -> u32 {
        let mut b = [0u8; 4];
        self.fill_bytes(&mut b);
        u32::from_le_bytes(b)
    }
    fn next_u64(&mut self) -> u64 {
        let mut b = [0u8; 8];
        self.fill_bytes(&mut b);
        u64::from_le_bytes(b)
    }
    fn fill_bytes(&mut self, dest: &mut [u8]) {
        let mut off = 0usize;
        while off < dest.len() {
            let mut h = Sha256::new();
            h.update(self.key);
            h.update(self.ctr.to_le_bytes());
            let d = h.finalize();
            let n = core::cmp::min(32, dest.len() - off);
            dest[off..off + n].copy_from_slice(&d[..n]);
            off += n;
            self.ctr = self.ctr.wrapping_add(1);
        }
    }
    fn try_fill_bytes(&mut self, dest: &mut [u8]) -> Result<(), opaque_ke::rand::Error> {
        self.fill_bytes(dest);
        Ok(())
    }
}

impl opaque_ke::rand::CryptoRng for SeededRng {}

// ---------------------------------------------------------------------------
// Cipher suite (identical on both sides — a mismatch fails the handshake)
// ---------------------------------------------------------------------------

pub const ARGON2_M_COST_KIB: u32 = 64 * 1024;
pub const ARGON2_T_COST: u32 = 3;
pub const ARGON2_P_COST: u32 = 1;

#[derive(Default)]
pub struct Argon2id64;

impl opaque_ke::ksf::Ksf for Argon2id64 {
    fn hash<L: opaque_ke::generic_array::ArrayLength<u8>>(
        &self,
        input: opaque_ke::generic_array::GenericArray<u8, L>,
    ) -> Result<opaque_ke::generic_array::GenericArray<u8, L>, opaque_ke::errors::InternalError> {
        let a = Argon2::new(
            opaque_ke::argon2::Algorithm::Argon2id,
            opaque_ke::argon2::Version::V0x13,
            opaque_ke::argon2::Params::new(ARGON2_M_COST_KIB, ARGON2_T_COST, ARGON2_P_COST, None)
                .expect("constant params"),
        );
        opaque_ke::ksf::Ksf::hash(&a, input)
    }
}

pub struct Suite;

impl CipherSuite for Suite {
    type OprfCs = opaque_ke::Ristretto255;
    type KeyExchange = opaque_ke::TripleDh<opaque_ke::Ristretto255, Sha256>;
    type Ksf = Argon2id64;
}

// ---------------------------------------------------------------------------
// Wire types
// ---------------------------------------------------------------------------

#[derive(Deserialize, Default)]
struct Req {
    op: String,
    #[serde(default)]
    pwd: String,
    #[serde(default)]
    user: String,
    #[serde(default)]
    state: String,
    #[serde(default)]
    msg: Vec<u8>,
    #[serde(default)]
    blob: Vec<u8>,
    #[serde(default)]
    mk: Vec<u8>,
    #[serde(default)]
    key: Vec<u8>,
    #[serde(default)]
    aad: String,
    /// Seed for a deterministic server-side RNG (Phase 3 durable flows).
    #[serde(default)]
    seed: Vec<u8>,
}

#[derive(Serialize)]
struct Resp {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    err: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    state: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    msg: Option<Vec<u8>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    session: Option<Vec<u8>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    export: Option<Vec<u8>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    mk: Option<Vec<u8>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    blob: Option<Vec<u8>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    record_len: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    has_user: Option<bool>,
}

impl Resp {
    fn ok() -> Self {
        Resp {
            ok: true,
            err: None,
            state: None,
            msg: None,
            session: None,
            export: None,
            mk: None,
            blob: None,
            record_len: None,
            has_user: None,
        }
    }
    fn fail(e: impl std::fmt::Debug) -> Self {
        Resp {
            ok: false,
            err: Some(format!("{e:?}")),
            ..Resp::ok()
        }
    }
}

// ---------------------------------------------------------------------------
// Instance state (per wasm instance: the server and the client never share one)
// ---------------------------------------------------------------------------

enum CState {
    Reg(ClientRegistrationStartResult<Suite>),
    Login(ClientLoginStartResult<Suite>),
}

struct Instance {
    counter: u64,
    client: HashMap<String, CState>,
    server: HashMap<String, ServerLoginStartResult<Suite>>,
    records: HashMap<String, Vec<u8>>,
    setup: Option<ServerSetup<Suite>>,
}

impl Instance {
    fn new() -> Self {
        Instance {
            counter: 0,
            client: HashMap::new(),
            server: HashMap::new(),
            records: HashMap::new(),
            setup: None,
        }
    }
    fn next_id(&mut self) -> String {
        self.counter += 1;
        format!("st-{}", self.counter)
    }
}

static mut SLOT: Option<Instance> = None;

// Single-threaded wasm: one instance per thread, no reentrancy.
#[allow(static_mut_refs)]
fn st() -> &'static mut Instance {
    unsafe {
        let slot = &mut *std::ptr::addr_of_mut!(SLOT);
        if slot.is_none() {
            *slot = Some(Instance::new());
        }
        slot.as_mut().unwrap()
    }
}

// ---------------------------------------------------------------------------
// Bindings around the master key
// ---------------------------------------------------------------------------

const KEK_INFO: &[u8] = b"hesabati/kek/v1";
const DATA_INFO: &[u8] = b"hesabati/data/v1";

fn kek(export_key: &[u8], salt: &[u8]) -> Result<[u8; 32], String> {
    let hk = Hkdf::<Sha256>::new(Some(salt), export_key);
    let mut k = [0u8; 32];
    hk.expand(KEK_INFO, &mut k).map_err(|e| format!("{e:?}"))?;
    Ok(k)
}

fn seal_with(key: &[u8; 32], msg: &[u8], aad: &[u8]) -> Vec<u8> {
    let mut nonce = [0u8; 12];
    opaque_ke::rand::RngCore::fill_bytes(&mut rng(), &mut nonce);
    let c = ChaCha20Poly1305::new(chacha20poly1305::Key::from_slice(key));
    let ct = c
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg,
                aad,
            },
        )
        .expect("aead");
    let mut out = nonce.to_vec();
    out.extend_from_slice(&ct);
    out
}

fn open_with(key: &[u8; 32], blob: &[u8], aad: &[u8]) -> Result<Vec<u8>, String> {
    if blob.len() < 28 {
        return Err("blob too short".into());
    }
    let (nonce, ct) = blob.split_at(12);
    let c = ChaCha20Poly1305::new(chacha20poly1305::Key::from_slice(key));
    c.decrypt(
        Nonce::from_slice(nonce),
        Payload {
            msg: ct,
            aad,
        },
    )
    .map_err(|_| "aead tag mismatch".to_string())
}

// ---------------------------------------------------------------------------
// Dispatch
// ---------------------------------------------------------------------------

fn handle_json(input: &str) -> String {
    let req: Req = match serde_json::from_str(input) {
        Ok(r) => r,
        Err(e) => return serde_json::to_string(&Resp::fail(e)).unwrap(),
    };
    let resp = dispatch(req);
    serde_json::to_string(&resp).unwrap_or_else(|_| "{\"ok\":false}".into())
}

fn dispatch(req: Req) -> Resp {
    match req.op.as_str() {
        // ---------------- client ----------------
        "c_reg_start" => {
            match ClientRegistration::<Suite>::start(&mut rng(), req.pwd.as_bytes()) {
                Ok(r) => {
                    let msg = r.message.serialize().to_vec();
                    let id = st().next_id();
                    st().client.insert(id.clone(), CState::Reg(r));
                    Resp {
                        state: Some(id),
                        msg: Some(msg),
                        ..Resp::ok()
                    }
                }
                Err(e) => Resp::fail(e),
            }
        }
        "c_reg_finish" => {
            let st = st();
            match st.client.remove(&req.state) {
                Some(CState::Reg(r)) => match r.state.finish(
                    &mut rng(),
                    req.pwd.as_bytes(),
                    match RegistrationResponse::deserialize(&req.msg) {
                        Ok(m) => m,
                        Err(e) => return Resp::fail(e),
                    },
                    ClientRegistrationFinishParameters::default(),
                ) {
                    // export_key يُشتق عند التسجيل أيضاً — يسمح بلفّ MK قبل أول دخول.
                    // يبقى على العميل فقط: لا يُرسل إلى الخادم ولا يُخزَّن.
                    Ok(f) => Resp {
                        msg: Some(f.message.serialize().to_vec()),
                        export: Some(f.export_key.to_vec()),
                        ..Resp::ok()
                    },
                    Err(e) => Resp::fail(e),
                },
                _ => Resp::fail("unknown client state"),
            }
        }
        "c_login_start" => match ClientLogin::<Suite>::start(&mut rng(), req.pwd.as_bytes()) {
            Ok(r) => {
                let msg = r.message.serialize().to_vec();
                let id = st().next_id();
                st().client.insert(id.clone(), CState::Login(r));
                Resp {
                    state: Some(id),
                    msg: Some(msg),
                    ..Resp::ok()
                }
            }
            Err(e) => Resp::fail(e),
        },
        "c_login_finish" => {
            let st = st();
            match st.client.remove(&req.state) {
                Some(CState::Login(r)) => match r.state.finish(
                    &mut rng(),
                    req.pwd.as_bytes(),
                    match CredentialResponse::deserialize(&req.msg) {
                        Ok(m) => m,
                        Err(e) => return Resp::fail(e),
                    },
                    ClientLoginFinishParameters::default(),
                ) {
                    Ok(f) => Resp {
                        msg: Some(f.message.serialize().to_vec()),
                        session: Some(f.session_key.to_vec()),
                        export: Some(f.export_key.to_vec()),
                        ..Resp::ok()
                    },
                    // Wrong password lands here: no key material is produced.
                    Err(e) => Resp::fail(e),
                },
                _ => Resp::fail("unknown client state"),
            }
        }
        // ---------------- server ----------------
        "s_reg_start" => {
            let st = st();
            if st.setup.is_none() {
                st.setup = Some(ServerSetup::<Suite>::new(&mut rng()));
            }
            let setup = st.setup.as_ref().unwrap();
            let parsed = match RegistrationRequest::deserialize(&req.msg) {
                Ok(m) => m,
                Err(e) => return Resp::fail(e),
            };
            match ServerRegistration::<Suite>::start(setup, parsed, req.user.as_bytes()) {
                Ok(r) => Resp {
                    msg: Some(r.message.serialize().to_vec()),
                    ..Resp::ok()
                },
                Err(e) => Resp::fail(e),
            }
        }
        "s_reg_finish" => {
            let st = st();
            match RegistrationUpload::<Suite>::deserialize(&req.msg) {
                Ok(u) => {
                    let rec = ServerRegistration::finish(u);
                    let bytes = rec.serialize().to_vec();
                    let len = bytes.len();
                    st.records.insert(req.user, bytes);
                    Resp {
                        record_len: Some(len),
                        ..Resp::ok()
                    }
                }
                Err(e) => Resp::fail(e),
            }
        }
        "s_login_start" => {
            let st = st();
            let setup = match st.setup.as_ref() {
                Some(s) => s,
                None => return Resp::fail("server setup missing"),
            };
            let record = match st.records.get(&req.user) {
                Some(r) => match ServerRegistration::<Suite>::deserialize(r) {
                    Ok(x) => x,
                    Err(e) => return Resp::fail(e),
                },
                None => return Resp::fail("unknown user"),
            };
            let parsed = match CredentialRequest::deserialize(&req.msg) {
                Ok(m) => m,
                Err(e) => return Resp::fail(e),
            };
            match ServerLogin::start(
                &mut rng(),
                setup,
                Some(record),
                parsed,
                req.user.as_bytes(),
                ServerLoginParameters::default(),
            ) {
                Ok(r) => {
                    let msg = r.message.serialize().to_vec();
                    let id = st.next_id();
                    st.server.insert(id.clone(), r);
                    Resp {
                        state: Some(id),
                        msg: Some(msg),
                        ..Resp::ok()
                    }
                }
                Err(e) => Resp::fail(e),
            }
        }
        "s_login_finish" => {
            let st = st();
            match st.server.remove(&req.state) {
                Some(r) => match CredentialFinalization::deserialize(&req.msg) {
                    Ok(f) => match r.state.finish(f, ServerLoginParameters::default()) {
                        Ok(res) => Resp {
                            session: Some(res.session_key.to_vec()),
                            ..Resp::ok()
                        },
                        Err(e) => Resp::fail(e),
                    },
                    Err(e) => Resp::fail(e),
                },
                // A replayed or expired flow id is simply unknown.
                None => Resp::fail("unknown or already used flow"),
            }
        }
        // ---- Phase 3: durable, replay-safe server state ----------------------
        // The caller stores (user, ke1 = req.msg, seed) and can rebuild an
        // identical state in any later invocation. No state is kept in memory.
        "s_login_start_seeded" => {
            if req.seed.len() < 16 {
                return Resp::fail("seed required");
            }
            let st = st();
            let setup = match st.setup.as_ref() {
                Some(s) => s,
                None => return Resp::fail("server setup missing"),
            };
            let record = match st.records.get(&req.user) {
                Some(r) => match ServerRegistration::<Suite>::deserialize(r) {
                    Ok(x) => x,
                    Err(e) => return Resp::fail(e),
                },
                None => return Resp::fail("unknown user"),
            };
            let mut seeded = seeded_rng(&req.seed);
            match ServerLogin::start(
                &mut seeded,
                setup,
                Some(record),
                match CredentialRequest::deserialize(&req.msg) {
                    Ok(m) => m,
                    Err(e) => return Resp::fail(e),
                },
                req.user.as_bytes(),
                ServerLoginParameters::default(),
            ) {
                Ok(r) => Resp {
                    msg: Some(r.message.serialize().to_vec()),
                    ..Resp::ok()
                },
                Err(e) => Resp::fail(e),
            }
        }
        // Consumes KE3 and proves the handshake. It deliberately returns no key
        // material: the session/export key is derived on the client only.
        "s_login_finish_seeded" => {
            if req.seed.len() < 16 {
                return Resp::fail("seed required");
            }
            let st = st();
            let setup = match st.setup.as_ref() {
                Some(s) => s,
                None => return Resp::fail("server setup missing"),
            };
            let record = match st.records.get(&req.user) {
                Some(r) => match ServerRegistration::<Suite>::deserialize(r) {
                    Ok(x) => x,
                    Err(e) => return Resp::fail(e),
                },
                None => return Resp::fail("unknown user"),
            };
            let mut seeded = seeded_rng(&req.seed);
            let server_start = match ServerLogin::start(
                &mut seeded,
                setup,
                Some(record),
                match CredentialRequest::deserialize(&req.blob) {
                    Ok(m) => m,
                    Err(e) => return Resp::fail(e),
                },
                req.user.as_bytes(),
                ServerLoginParameters::default(),
            ) {
                Ok(x) => x,
                Err(e) => return Resp::fail(e),
            };
            match CredentialFinalization::deserialize(&req.msg) {
                Ok(f) => match server_start.state.finish(f, ServerLoginParameters::default()) {
                    Ok(_res) => Resp::ok(),
                    Err(e) => Resp::fail(e),
                },
                Err(e) => Resp::fail(e),
            }
        }
        // ---------------- stateless edge mode (durable setup + records) ----------------
        // The Edge Function has no durable memory, so the server setup is derived
        // deterministically from a single 32-byte secret held only in the host's
        // secret environment. Every isolate therefore shares one stable identity.
        "s_setup_from_secret" => {
            let st = st();
            if req.blob.len() < 32 {
                return Resp::fail("setup secret too short");
            }
            let mut seeded = seeded_rng(&req.blob);
            st.setup = Some(ServerSetup::<Suite>::new(&mut seeded));
            Resp::ok()
        }
        // Hydrates a registration record from durable storage (Postgres) so that
        // a login handled by *any* isolate sees it.
        "s_record_import" => {
            let st = st();
            if req.user.is_empty() || req.blob.is_empty() {
                return Resp::fail("user and record required");
            }
            if st.records.len() > 64 {
                st.records.clear();
            }
            st.records.insert(req.user.clone(), req.blob.clone());
            Resp::ok()
        }
        // Exports the freshly created record so it can be persisted.
        "s_record_export" => {
            let st = st();
            match st.records.get(&req.user) {
            Some(r) => Resp {
                blob: Some(r.clone()),
                ..Resp::ok()
            },
            None => Resp::fail("unknown user"),
            }
        }
        "s_has_user" => Resp {
            has_user: Some(st().records.contains_key(&req.user)),
            ..Resp::ok()
        },
        // ---------------- key wrapping (client only) ----------------
        "wrap" => {
            if req.mk.len() != 32 {
                return Resp::fail("mk must be 32 bytes");
            }
            let mut salt = [0u8; 16];
            opaque_ke::rand::RngCore::fill_bytes(&mut rng(), &mut salt);
            let k = match kek(&req.key, &salt) {
                Ok(k) => k,
                Err(e) => return Resp::fail(e),
            };
            let body = seal_with(&k, &req.mk, b"hesabati/mk-wrap/v1");
            let mut out = salt.to_vec();
            out.extend_from_slice(&body);
            Resp {
                blob: Some(out),
                ..Resp::ok()
            }
        }
        "unwrap" => {
            if req.blob.len() < 16 + 28 {
                return Resp::fail("blob too short");
            }
            let (salt, body) = req.blob.split_at(16);
            let k = match kek(&req.key, salt) {
                Ok(k) => k,
                Err(e) => return Resp::fail(e),
            };
            match open_with(&k, body, b"hesabati/mk-wrap/v1") {
                Ok(mk) => Resp {
                    mk: Some(mk),
                    ..Resp::ok()
                },
                Err(e) => Resp::fail(e),
            }
        }
        // Emulates the app's per-operation AEAD: AAD binds the row to user_id.
        "seal" => {
            if req.mk.len() != 32 {
                return Resp::fail("mk must be 32 bytes");
            }
            let hk = Hkdf::<Sha256>::new(Some(b"hesabati-data-salt"), &req.mk);
            let mut k = [0u8; 32];
            if let Err(e) = hk.expand(DATA_INFO, &mut k) {
                return Resp::fail(e);
            }
            Resp {
                blob: Some(seal_with(&k, &req.msg, req.aad.as_bytes())),
                ..Resp::ok()
            }
        }
        "open" => {
            if req.mk.len() != 32 {
                return Resp::fail("mk must be 32 bytes");
            }
            let hk = Hkdf::<Sha256>::new(Some(b"hesabati-data-salt"), &req.mk);
            let mut k = [0u8; 32];
            if let Err(e) = hk.expand(DATA_INFO, &mut k) {
                return Resp::fail(e);
            }
            match open_with(&k, &req.blob, req.aad.as_bytes()) {
                Ok(m) => Resp {
                    msg: Some(m),
                    ..Resp::ok()
                },
                Err(e) => Resp::fail(e),
            }
        }
        other => Resp::fail(format!("unknown op {other}")),
    }
}

// ---------------------------------------------------------------------------
// Raw ABI
// ---------------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn poc_alloc(len: usize) -> *mut u8 {
    let mut buf = Vec::<u8>::with_capacity(len.max(1));
    let ptr = buf.as_mut_ptr();
    std::mem::forget(buf);
    ptr
}

#[no_mangle]
pub unsafe extern "C" fn poc_dealloc(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        drop(Vec::from_raw_parts(ptr, 0, len));
    }
}

/// Returns `(out_ptr << 32) | out_len`. The caller reads that many bytes and
/// then calls `poc_dealloc`. The buffer is owned by the module until then.
#[no_mangle]
pub unsafe extern "C" fn poc_handle(ptr: *const u8, len: usize) -> u64 {
    let input = std::slice::from_raw_parts(ptr, len);
    let text = String::from_utf8_lossy(input);
    let out = handle_json(&text);
    let mut buf = out.into_bytes().into_boxed_slice();
    let out_ptr = buf.as_mut_ptr();
    let out_len = buf.len();
    std::mem::forget(buf);
    ((out_ptr as u64) << 32) | (out_len as u64 & 0xffff_ffff)
}
