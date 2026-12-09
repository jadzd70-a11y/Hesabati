//! # Hesabati — OPAQUE (RFC 9807) proof of concept
//!
//! **Scope of this crate: nothing else.** It is a standalone workspace member
//! (`poc/opaque-poc`) that proves the *mechanics* the final design depends on.
//! It is not imported by the Flutter app, it does not touch any table, and it
//! ships no APK.
//!
//! What it proves, with executable evidence:
//!
//! 1. Registration / login round trip with `opaque-ke` 4.0.1 (the released
//!    version whose CHANGELOG says "Synced implementation with RFC 9807").
//! 2. The **export key** (the OPAQUE "shared secret" channel) is *stable* across
//!    independent logins — this is the property that lets a password-derived
//!    KEK decrypt the same wrapped master key (MK) on a brand-new device.
//! 3. That export key is turned into a KEK via HKDF-SHA256 (domain separated
//!    from the authentication channel) and used to AEAD-wrap a dummy 32-byte MK.
//! 4. The server never obtains the export key or the KEK: it only ever holds
//!    `ServerSetup` + a `ServerRegistration` record.
//! 5. Wrong password, tampered record, and tampered wrapped blob all fail
//!    closed (no MK).
//! 6. A C ABI (`extern "C"`) surface — the exact ABI `dart:ffi` uses — is
//!    exercised by `c/ffi_smoke.c`, so "Flutter FFI works" is not assumed.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use opaque_ke::argon2::Argon2;
use opaque_ke::ciphersuite::CipherSuite;
use rand::rngs::OsRng;
use opaque_ke::{
    ClientLogin, ClientLoginFinishParameters, ClientRegistration,
    ClientRegistrationFinishParameters, CredentialFinalization, CredentialRequest,
    CredentialResponse, RegistrationRequest, RegistrationResponse, RegistrationUpload,
    ServerLogin, ServerLoginParameters, ServerRegistration, ServerSetup,
};
use sha2::Sha256;

/// Domain separation: the authentication channel and the key-encryption channel
/// are derived from the same OPAQUE export key with different labels, so a
/// leaked session key can never be replayed as a KEK.
pub const KEK_INFO: &[u8] = b"hesabati/kek/v1";
pub const MK_WRAP_AAD: &[u8] = b"hesabati/mk-wrap/v1";

/// Argon2id parameters we intend to ship (RFC 9106 second recommended option:
/// 64 MiB, t=3, p=1). Recorded here so the PoC measures the real cost.
pub const ARGON2_M_COST_KIB: u32 = 64 * 1024; // 64 MiB
pub const ARGON2_T_COST: u32 = 3;
pub const ARGON2_P_COST: u32 = 1;

pub fn argon2_params() -> opaque_ke::argon2::Params {
    opaque_ke::argon2::Params::new(ARGON2_M_COST_KIB, ARGON2_T_COST, ARGON2_P_COST, None)
        .expect("argon2 params are constants and therefore valid")
}

pub fn argon2id() -> Argon2<'static> {
    Argon2::new(
        opaque_ke::argon2::Algorithm::Argon2id,
        opaque_ke::argon2::Version::V0x13,
        argon2_params(),
    )
}

/// Argon2id KSF wrapper.
///
/// `opaque-ke` instantiates the KSF with `Default::default()`, so binding
/// `type Ksf = Argon2<'static>` silently gives the *crate default* parameters.
/// This wrapper exists to prove the parameters can be pinned to something we
/// choose and audit (64 MiB / t=3 / p=1) instead of inheriting a default.
#[derive(Default)]
pub struct Argon2id64;

impl opaque_ke::ksf::Ksf for Argon2id64 {
    fn hash<L: opaque_ke::generic_array::ArrayLength<u8>>(
        &self,
        input: opaque_ke::generic_array::GenericArray<u8, L>,
    ) -> Result<opaque_ke::generic_array::GenericArray<u8, L>, opaque_ke::errors::InternalError> {
        opaque_ke::ksf::Ksf::hash(&argon2id(), input)
    }
}

/// The cipher suite: ristretto255 OPRF + TripleDH(SHA-256) + Argon2id KSF.
pub struct HesabatiSuite;

impl CipherSuite for HesabatiSuite {
    type OprfCs = opaque_ke::Ristretto255;
    type KeyExchange = opaque_ke::TripleDh<opaque_ke::Ristretto255, Sha256>;
    type Ksf = Argon2id64;
}

#[derive(Debug)]
pub struct LoginSecrets {
    /// Proves the login succeeded; never used for encryption.
    pub session_key: Vec<u8>,
    /// Deterministic per (password, record). Seeds the KEK. Never sent anywhere.
    pub export_key: Vec<u8>,
}

#[derive(Debug)]
pub struct PocError(pub String);

impl std::fmt::Display for PocError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for PocError {}

fn err<E: std::fmt::Debug>(e: E) -> PocError {
    PocError(format!("{e:?}"))
}

/// Registration: server keeps `record`, client keeps nothing but the password.
pub fn register(
    setup: &ServerSetup<HesabatiSuite>,
    username: &str,
    password: &str,
) -> Result<Vec<u8>, PocError> {
    let start = ClientRegistration::<HesabatiSuite>::start(&mut OsRng, password.as_bytes())
        .map_err(err)?;
    let request = start.message.serialize();

    let server_start = ServerRegistration::<HesabatiSuite>::start(
        setup,
        RegistrationRequest::deserialize(&request).map_err(err)?,
        username.as_bytes(),
    )
    .map_err(err)?;
    let response = server_start.message.serialize();

    let client_finish = start
        .state
        .finish(
            &mut OsRng,
            password.as_bytes(),
            RegistrationResponse::deserialize(&response).map_err(err)?,
            ClientRegistrationFinishParameters::default(),
        )
        .map_err(err)?;

    let upload = client_finish.message.serialize();
    let record = ServerRegistration::finish(
        RegistrationUpload::<HesabatiSuite>::deserialize(&upload).map_err(err)?,
    );
    Ok(record.serialize().to_vec())
}

/// Login: returns session + export key, or an error (wrong password, tampered
/// record). Nothing here is decryptable by the server.
pub fn login(
    setup: &ServerSetup<HesabatiSuite>,
    username: &str,
    password: &str,
    record: &[u8],
) -> Result<LoginSecrets, PocError> {
    let client_start =
        ClientLogin::<HesabatiSuite>::start(&mut OsRng, password.as_bytes()).map_err(err)?;
    let request = client_start.message.serialize();

    let stored =
        ServerRegistration::<HesabatiSuite>::deserialize(record).map_err(err)?;
    let server_start = ServerLogin::start(
        &mut OsRng,
        setup,
        Some(stored),
        CredentialRequest::deserialize(&request).map_err(err)?,
        username.as_bytes(),
        ServerLoginParameters::default(),
    )
    .map_err(err)?;
    let response = server_start.message.serialize();

    // Client-side failure point: a wrong password is detected here, before any
    // key material is released.
    let client_finish = client_start
        .state
        .finish(
            &mut OsRng,
            password.as_bytes(),
            CredentialResponse::deserialize(&response).map_err(err)?,
            ClientLoginFinishParameters::default(),
        )
        .map_err(err)?;

    let finalization = client_finish.message.serialize();
    let server_finish = server_start
        .state
        .finish(
            CredentialFinalization::deserialize(&finalization).map_err(err)?,
            ServerLoginParameters::default(),
        )
        .map_err(err)?;

    // Both sides must agree on the session key, otherwise the transcript was
    // tampered with in flight.
    if server_finish.session_key.as_slice() != client_finish.session_key.as_slice() {
        return Err(PocError("session key mismatch".into()));
    }

    Ok(LoginSecrets {
        session_key: client_finish.session_key.to_vec(),
        export_key: client_finish.export_key.to_vec(),
    })
}

/// export_key -> KEK. `salt` is random per wrap and stored next to the blob.
pub fn kek_from_export_key(export_key: &[u8], salt: &[u8]) -> Result<[u8; 32], PocError> {
    let hk = Hkdf::<Sha256>::new(Some(salt), export_key);
    let mut kek = [0u8; 32];
    hk.expand(KEK_INFO, &mut kek).map_err(err)?;
    Ok(kek)
}

/// Wrap the master key with an *already derived* KEK.
/// Output layout: `nonce(12) || ciphertext+tag(48)`. No salt inside: in the real
/// schema the HKDF salt lives in the `keyring_wraps` row, so it is never
/// confused with a second, unused salt.
pub fn wrap_mk_with_kek(kek: &[u8; 32], mk: &[u8; 32]) -> Vec<u8> {
    let mut nonce_bytes = [0u8; 12];
    use rand::RngCore;
    OsRng.fill_bytes(&mut nonce_bytes);

    let cipher = ChaCha20Poly1305::new(chacha20poly1305::Key::from_slice(kek));
    let ct = cipher
        .encrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload {
                msg: mk,
                aad: MK_WRAP_AAD,
            },
        )
        .expect("AEAD encryption cannot fail for a 32-byte message");

    let mut out = Vec::with_capacity(12 + ct.len());
    out.extend_from_slice(&nonce_bytes);
    out.extend_from_slice(&ct);
    out
}

/// Inverse of [`wrap_mk_with_kek`]. Any tampering (blob or AAD) fails the tag.
pub fn unwrap_mk_with_kek(kek: &[u8; 32], blob: &[u8]) -> Result<[u8; 32], PocError> {
    if blob.len() != 12 + 32 + 16 {
        return Err(PocError("wrapped blob has unexpected length".into()));
    }
    let (nonce_bytes, ct) = blob.split_at(12);
    let cipher = ChaCha20Poly1305::new(chacha20poly1305::Key::from_slice(kek));
    let pt = cipher
        .decrypt(
            Nonce::from_slice(nonce_bytes),
            Payload {
                msg: ct,
                aad: MK_WRAP_AAD,
            },
        )
        .map_err(|_| PocError("AEAD tag mismatch (wrong key or tampered data)".into()))?;
    let mut mk = [0u8; 32];
    if pt.len() != 32 {
        return Err(PocError("unexpected MK length".into()));
    }
    mk.copy_from_slice(&pt);
    Ok(mk)
}

/// End-to-end wrap: random HKDF salt is generated and stored **inside** the
/// blob as `salt(16) || nonce(12) || ct`, so the caller only needs the
/// password-derived export key.
pub fn wrap_mk(export_key: &[u8], mk: &[u8; 32]) -> Vec<u8> {
    let mut salt = [0u8; 16];
    use rand::RngCore;
    OsRng.fill_bytes(&mut salt);
    let kek = kek_from_export_key(export_key, &salt)
        .expect("HKDF with 32-byte output cannot fail");
    let inner = wrap_mk_with_kek(&kek, mk);
    let mut out = Vec::with_capacity(16 + inner.len());
    out.extend_from_slice(&salt);
    out.extend_from_slice(&inner);
    out
}

/// End-to-end unwrap: reads the salt out of the blob, re-derives the KEK from
/// the export key, and returns the MK only if the AEAD tag verifies.
pub fn unwrap_mk(export_key: &[u8], blob: &[u8]) -> Result<[u8; 32], PocError> {
    if blob.len() != 16 + 12 + 32 + 16 {
        return Err(PocError("wrapped blob has unexpected length".into()));
    }
    let (salt, inner) = blob.split_at(16);
    let kek = kek_from_export_key(export_key, salt)?;
    unwrap_mk_with_kek(&kek, inner)
}

// ---------------------------------------------------------------------------
// C ABI — the same ABI `dart:ffi` binds to. Exercised by c/ffi_smoke.c.
// ---------------------------------------------------------------------------

use std::sync::OnceLock;

static FFI_SETUP: OnceLock<ServerSetup<HesabatiSuite>> = OnceLock::new();

fn ffi_setup() -> &'static ServerSetup<HesabatiSuite> {
    FFI_SETUP.get_or_init(|| ServerSetup::<HesabatiSuite>::new(&mut OsRng))
}

pub const POC_OK: i32 = 0;
pub const POC_ERR: i32 = -1;
pub const POC_WRONG_PASSWORD: i32 = -2;
pub const POC_TAMPERED: i32 = -3;
pub const POC_BUFFER_TOO_SMALL: i32 = -4;

/// Register a demo account. Writes the server record into `record_out`.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_register(
    password: *const u8,
    password_len: usize,
    record_out: *mut u8,
    record_cap: usize,
    record_len_out: *mut usize,
) -> i32 {
    if password.is_null() || record_out.is_null() || record_len_out.is_null() {
        return POC_ERR;
    }
    let password = std::slice::from_raw_parts(password, password_len);
    let password = match std::str::from_utf8(password) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let record = match register(ffi_setup(), "demo-user", password) {
        Ok(r) => r,
        Err(_) => return POC_ERR,
    };
    if record.len() > record_cap {
        return POC_BUFFER_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(record.as_ptr(), record_out, record.len());
    *record_len_out = record.len();
    POC_OK
}

/// Login and return the 32-byte export key.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_login_export_key(
    password: *const u8,
    password_len: usize,
    record: *const u8,
    record_len: usize,
    export_key_out: *mut u8,
) -> i32 {
    if password.is_null() || record.is_null() || export_key_out.is_null() {
        return POC_ERR;
    }
    let password = std::slice::from_raw_parts(password, password_len);
    let password = match std::str::from_utf8(password) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let record = std::slice::from_raw_parts(record, record_len);
    match login(ffi_setup(), "demo-user", password, record) {
        Ok(secrets) => {
            // The export key is 64 bytes for Ristretto255/SHA-512; copy it
            // whole so no truncation happens silently.
            let key = &secrets.export_key;
            let n = key.len().min(64);
            std::ptr::copy_nonoverlapping(key.as_ptr(), export_key_out, n);
            POC_OK
        }
        Err(_) => POC_WRONG_PASSWORD,
    }
}

/// Wrap a dummy MK with a KEK derived from `export_key`.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_wrap_mk(
    export_key: *const u8,
    export_key_len: usize,
    mk: *const u8,
    blob_out: *mut u8,
    blob_cap: usize,
    blob_len_out: *mut usize,
) -> i32 {
    if export_key.is_null() || mk.is_null() || blob_out.is_null() || blob_len_out.is_null() {
        return POC_ERR;
    }
    let export_key = std::slice::from_raw_parts(export_key, export_key_len);
    let mut mk32 = [0u8; 32];
    mk32.copy_from_slice(std::slice::from_raw_parts(mk, 32));
    let blob = wrap_mk(export_key, &mk32);
    if blob.len() > blob_cap {
        return POC_BUFFER_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(blob.as_ptr(), blob_out, blob.len());
    *blob_len_out = blob.len();
    POC_OK
}

/// Unwrap and compare against an expected MK (constant-ish demo check).
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_unwrap_mk(
    export_key: *const u8,
    export_key_len: usize,
    blob: *const u8,
    blob_len: usize,
    expected_mk: *const u8,
) -> i32 {
    if export_key.is_null() || blob.is_null() || expected_mk.is_null() {
        return POC_ERR;
    }
    let export_key = std::slice::from_raw_parts(export_key, export_key_len);
    let blob = std::slice::from_raw_parts(blob, blob_len);
    let expected = std::slice::from_raw_parts(expected_mk, 32);
    match unwrap_mk(export_key, blob) {
        Ok(mk) => {
            if mk == expected {
                POC_OK
            } else {
                POC_TAMPERED
            }
        }
        Err(_) => POC_TAMPERED,
    }
}

/// Allocation helper for `dart:ffi` (no extra Dart package needed).
/// # Safety
/// Must be released exactly once with [`poc_dealloc`] and the same length.
#[no_mangle]
pub extern "C" fn poc_alloc(len: usize) -> *mut u8 {
    let mut buf = Vec::<u8>::with_capacity(len.max(1));
    let ptr = buf.as_mut_ptr();
    std::mem::forget(buf);
    ptr
}

/// # Safety
/// `ptr` must come from [`poc_alloc`] with the same `len`.
#[no_mangle]
pub unsafe extern "C" fn poc_dealloc(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        drop(Vec::from_raw_parts(ptr, 0, len));
    }
}

// ---------------------------------------------------------------------------
// Split (network) client ABI — المرحلة 5
//
// `poc_register`/`poc_login_export_key` تشغّل الطرفين محلياً (إثبات مفهوم).
// هذه الأربع تُصدِّر **نصف العميل** فقط، ليتكلم مع خادم OPAQUE حقيقي:
//   c_reg_start  : كلمة السر ⇒ (state, KE1 = RegistrationRequest)
//   c_reg_finish : (state, KE2 = RegistrationResponse) ⇒ upload
//   c_login_start: كلمة السر ⇒ (state, KE1 = CredentialRequest)
//   c_login_finish: (state, KE2 = CredentialResponse) ⇒ KE3 + export_key
// لا يُخزَّن أي سرّ بين الاستدعاءات سوى حالة المصافحة، وتُستهلك مرة واحدة.
// ---------------------------------------------------------------------------

use std::collections::HashMap;
use std::sync::Mutex;

#[derive(Default)]
struct SplitState {
    reg: HashMap<u32, ClientRegistration<HesabatiSuite>>,
    login: HashMap<u32, ClientLogin<HesabatiSuite>>,
    next: u32,
}

fn split() -> &'static Mutex<SplitState> {
    static S: OnceLock<Mutex<SplitState>> = OnceLock::new();
    S.get_or_init(|| Mutex::new(SplitState { reg: HashMap::new(), login: HashMap::new(), next: 1 }))
}

unsafe fn copy_out(src: &[u8], out: *mut u8, cap: usize, len_out: *mut usize) -> i32 {
    if out.is_null() || len_out.is_null() {
        return POC_ERR;
    }
    if src.len() > cap {
        return POC_BUFFER_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(src.as_ptr(), out, src.len());
    *len_out = src.len();
    POC_OK
}

/// يبدأ تسجيل عميل: يعيد KE1 + معرّف الحالة.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_c_reg_start(
    password: *const u8,
    password_len: usize,
    msg_out: *mut u8,
    msg_cap: usize,
    msg_len_out: *mut usize,
    state_out: *mut u32,
) -> i32 {
    if password.is_null() || state_out.is_null() {
        return POC_ERR;
    }
    let pwd = match std::str::from_utf8(std::slice::from_raw_parts(password, password_len)) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let started = match ClientRegistration::<HesabatiSuite>::start(&mut OsRng, pwd.as_bytes()) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let state = started.state;
    let msg = started.message.serialize().to_vec();
    let rc = copy_out(&msg, msg_out, msg_cap, msg_len_out);
    if rc != POC_OK {
        return rc;
    }
    let mut g = match split().lock() {
        Ok(g) => g,
        Err(_) => return POC_ERR,
    };
    let id = g.next;
    g.next = g.next.wrapping_add(1);
    g.reg.insert(id, state);
    *state_out = id;
    POC_OK
}

/// يكمل التسجيل: (state, KE2) ⇒ upload (يُرسل للخادم ليخزّنه).
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_c_reg_finish(
    state_id: u32,
    password: *const u8,
    password_len: usize,
    server_msg: *const u8,
    server_msg_len: usize,
    upload_out: *mut u8,
    upload_cap: usize,
    upload_len_out: *mut usize,
) -> i32 {
    if password.is_null() || server_msg.is_null() {
        return POC_ERR;
    }
    let pwd = match std::str::from_utf8(std::slice::from_raw_parts(password, password_len)) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let state = {
        let mut g = match split().lock() {
            Ok(g) => g,
            Err(_) => return POC_ERR,
        };
        match g.reg.remove(&state_id) {
            Some(s) => s,
            None => return POC_ERR,
        }
    };
    let resp = match RegistrationResponse::deserialize(std::slice::from_raw_parts(server_msg, server_msg_len)) {
        Ok(r) => r,
        Err(_) => return POC_ERR,
    };
    let fin = match state.finish(
        &mut OsRng,
        pwd.as_bytes(),
        resp,
        ClientRegistrationFinishParameters::default(),
    ) {
        Ok(f) => f,
        Err(_) => return POC_ERR,
    };
    let upload = fin.message.serialize().to_vec();
    copy_out(&upload, upload_out, upload_cap, upload_len_out)
}

/// يبدأ دخول عميل: يعيد KE1 + معرّف الحالة.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_c_login_start(
    password: *const u8,
    password_len: usize,
    msg_out: *mut u8,
    msg_cap: usize,
    msg_len_out: *mut usize,
    state_out: *mut u32,
) -> i32 {
    if password.is_null() || state_out.is_null() {
        return POC_ERR;
    }
    let pwd = match std::str::from_utf8(std::slice::from_raw_parts(password, password_len)) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let started = match ClientLogin::<HesabatiSuite>::start(&mut OsRng, pwd.as_bytes()) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let state = started.state;
    let msg = started.message.serialize().to_vec();
    let rc = copy_out(&msg, msg_out, msg_cap, msg_len_out);
    if rc != POC_OK {
        return rc;
    }
    let mut g = match split().lock() {
        Ok(g) => g,
        Err(_) => return POC_ERR,
    };
    let id = g.next;
    g.next = g.next.wrapping_add(1);
    g.login.insert(id, state);
    *state_out = id;
    POC_OK
}

/// يكمل الدخول: (state, KE2) ⇒ KE3 + export_key (64 بايت).
/// رفض الخادم يظهر هنا كفشل في `finish` — لا مفتاح استخراج.
/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_c_login_finish(
    state_id: u32,
    password: *const u8,
    password_len: usize,
    server_msg: *const u8,
    server_msg_len: usize,
    ke3_out: *mut u8,
    ke3_cap: usize,
    ke3_len_out: *mut usize,
    export_out: *mut u8,
    export_cap: usize,
) -> i32 {
    if password.is_null() || server_msg.is_null() || export_out.is_null() {
        return POC_ERR;
    }
    let pwd = match std::str::from_utf8(std::slice::from_raw_parts(password, password_len)) {
        Ok(p) => p,
        Err(_) => return POC_ERR,
    };
    let state = {
        let mut g = match split().lock() {
            Ok(g) => g,
            Err(_) => return POC_ERR,
        };
        match g.login.remove(&state_id) {
            Some(s) => s,
            None => return POC_ERR,
        }
    };
    let resp = match CredentialResponse::deserialize(std::slice::from_raw_parts(server_msg, server_msg_len)) {
        Ok(r) => r,
        Err(_) => return POC_ERR,
    };
    let fin = match state.finish(
        &mut OsRng,
        pwd.as_bytes(),
        resp,
        ClientLoginFinishParameters::default(),
    ) {
        Ok(f) => f,
        Err(_) => return POC_WRONG_PASSWORD,
    };
    let ke3 = fin.message.serialize().to_vec();
    let rc = copy_out(&ke3, ke3_out, ke3_cap, ke3_len_out);
    if rc != POC_OK {
        return rc;
    }
    let export = fin.export_key.to_vec();
    if export.len() > export_cap {
        return POC_BUFFER_TOO_SMALL;
    }
    std::ptr::copy_nonoverlapping(export.as_ptr(), export_out, export.len());
    POC_OK
}

// ---------------------------------------------------------------------------
// Split server ABI — النصف الخادم لنفس بروتوكول OPAQUE (نفس ServerSetup
// ونفس المعاملات). يخدم اختبار الدورة الكاملة على الجهاز فقط.
// ---------------------------------------------------------------------------

struct SrvState {
    records: HashMap<Vec<u8>, Vec<u8>>,
    pending: HashMap<u32, ServerLogin<HesabatiSuite>>,
    next: u32,
}

fn srv() -> &'static Mutex<SrvState> {
    static S: OnceLock<Mutex<SrvState>> = OnceLock::new();
    S.get_or_init(|| {
        Mutex::new(SrvState { records: HashMap::new(), pending: HashMap::new(), next: 1 })
    })
}

/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_s_reg_start(
    user: *const u8,
    user_len: usize,
    req: *const u8,
    req_len: usize,
    resp_out: *mut u8,
    resp_cap: usize,
    resp_len_out: *mut usize,
) -> i32 {
    if user.is_null() || req.is_null() {
        return POC_ERR;
    }
    let user = std::slice::from_raw_parts(user, user_len);
    let parsed = match RegistrationRequest::deserialize(std::slice::from_raw_parts(req, req_len)) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let started = match ServerRegistration::<HesabatiSuite>::start(ffi_setup(), parsed, user) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    copy_out(&started.message.serialize(), resp_out, resp_cap, resp_len_out)
}

/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_s_reg_finish(
    user: *const u8,
    user_len: usize,
    upload: *const u8,
    upload_len: usize,
) -> i32 {
    if user.is_null() || upload.is_null() {
        return POC_ERR;
    }
    let user = std::slice::from_raw_parts(user, user_len).to_vec();
    let up = match RegistrationUpload::<HesabatiSuite>::deserialize(std::slice::from_raw_parts(
        upload, upload_len,
    )) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let record = ServerRegistration::<HesabatiSuite>::finish(up).serialize().to_vec();
    let mut g = match srv().lock() {
        Ok(g) => g,
        Err(_) => return POC_ERR,
    };
    g.records.insert(user, record);
    POC_OK
}

/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_s_login_start(
    user: *const u8,
    user_len: usize,
    ke1: *const u8,
    ke1_len: usize,
    ke2_out: *mut u8,
    ke2_cap: usize,
    ke2_len_out: *mut usize,
    state_out: *mut u32,
) -> i32 {
    if user.is_null() || ke1.is_null() || state_out.is_null() {
        return POC_ERR;
    }
    let user = std::slice::from_raw_parts(user, user_len).to_vec();
    let parsed = match CredentialRequest::deserialize(std::slice::from_raw_parts(ke1, ke1_len)) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let record = {
        let g = match srv().lock() {
            Ok(g) => g,
            Err(_) => return POC_ERR,
        };
        match g.records.get(&user) {
            Some(r) => r.clone(),
            None => return POC_ERR,
        }
    };
    let reg = match ServerRegistration::<HesabatiSuite>::deserialize(&record) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let started = match ServerLogin::start(
        &mut OsRng,
        ffi_setup(),
        Some(reg),
        parsed,
        &user,
        ServerLoginParameters::default(),
    ) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    let rc = copy_out(&started.message.serialize(), ke2_out, ke2_cap, ke2_len_out);
    if rc != POC_OK {
        return rc;
    }
    let mut g = match srv().lock() {
        Ok(g) => g,
        Err(_) => return POC_ERR,
    };
    let id = g.next;
    g.next = g.next.wrapping_add(1);
    g.pending.insert(id, started.state);
    *state_out = id;
    POC_OK
}

/// # Safety
/// All pointers must be valid for the lengths given.
#[no_mangle]
pub unsafe extern "C" fn poc_s_login_finish(
    state_id: u32,
    ke3: *const u8,
    ke3_len: usize,
) -> i32 {
    if ke3.is_null() {
        return POC_ERR;
    }
    let state = {
        let mut g = match srv().lock() {
            Ok(g) => g,
            Err(_) => return POC_ERR,
        };
        match g.pending.remove(&state_id) {
            Some(s) => s,
            None => return POC_ERR,
        }
    };
    let fin = match CredentialFinalization::deserialize(std::slice::from_raw_parts(ke3, ke3_len)) {
        Ok(v) => v,
        Err(_) => return POC_ERR,
    };
    match state.finish(fin, ServerLoginParameters::default()) {
        Ok(_) => POC_OK,
        Err(_) => POC_WRONG_PASSWORD,
    }
}
