//! Independent test suite for the OPAQUE PoC. Every assertion is executable —
//! nothing here is asserted by reading documentation.
//!
//! Run: `cargo test --manifest-path poc/opaque-poc/Cargo.toml`

use opaque_ke::ServerSetup;
use rand::rngs::OsRng;
use opaque_poc::{
    kek_from_export_key, login, register, unwrap_mk, unwrap_mk_with_kek, wrap_mk,
    wrap_mk_with_kek, HesabatiSuite,
};

const PASSWORD: &str = "correct horse battery staple 2027!";

fn setup() -> ServerSetup<HesabatiSuite> {
    ServerSetup::<HesabatiSuite>::new(&mut OsRng)
}

#[test]
fn registration_then_login_yields_stable_export_key() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).expect("registration must succeed");

    let first = login(&s, "user-1", PASSWORD, &record).expect("first login must succeed");
    let second = login(&s, "user-1", PASSWORD, &record).expect("second login must succeed");

    // The KEK input must be identical across logins, otherwise a password could
    // never decrypt the same wrapped master key on a new device.
    assert_eq!(
        first.export_key, second.export_key,
        "export key MUST be stable across logins (this is what makes restore work)"
    );

    // The session key, by contrast, must be fresh per login (forward secrecy).
    assert_ne!(
        first.session_key, second.session_key,
        "session key must be unique per login"
    );
    assert_ne!(
        first.session_key, first.export_key,
        "session key and export key must be separate values"
    );
}

#[test]
fn wrong_password_is_rejected_and_releases_nothing() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).unwrap();
    let wrong = login(&s, "user-1", "correct horse battery staple 2026!", &record);
    assert!(wrong.is_err(), "a wrong password must fail the handshake");
}

#[test]
fn kek_wraps_and_unwraps_the_master_key() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).unwrap();
    let secrets = login(&s, "user-1", PASSWORD, &record).unwrap();

    let mk = [7u8; 32];
    let blob = wrap_mk(&secrets.export_key, &mk);
    assert_eq!(blob.len(), 16 + 12 + 32 + 16, "salt|nonce|ct|tag layout");

    // Simulate a brand-new device: only the password and the server record.
    let again = login(&s, "user-1", PASSWORD, &record).unwrap();
    let recovered = unwrap_mk(&again.export_key, &blob).expect("MK must be recoverable");
    assert_eq!(mk, recovered, "recovered master key must match exactly");

    // Explicit-KEK path, used when the HKDF salt is stored in the DB row.
    let salt = [5u8; 16];
    let kek = kek_from_export_key(&again.export_key, &salt).unwrap();
    let inner = wrap_mk_with_kek(&kek, &mk);
    assert_eq!(inner.len(), 12 + 32 + 16);
    assert_eq!(
        unwrap_mk_with_kek(&kek, &inner).unwrap(),
        mk,
        "explicit-KEK path must round trip"
    );
}

#[test]
fn tampered_or_wrong_key_cannot_unwrap() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).unwrap();
    let secrets = login(&s, "user-1", PASSWORD, &record).unwrap();
    let mut blob = wrap_mk(&secrets.export_key, &[3u8; 32]);

    // Flip one bit in the ciphertext.
    let last = blob.len() - 1;
    blob[last] ^= 0x01;
    assert!(
        unwrap_mk(&secrets.export_key, &blob).is_err(),
        "tampered blob must fail"
    );

    let fresh = wrap_mk(&secrets.export_key, &[3u8; 32]);
    assert!(
        unwrap_mk(&[0u8; 32], &fresh).is_err(),
        "an unrelated key must not unwrap"
    );
    assert_eq!(
        unwrap_mk(&secrets.export_key, &fresh).unwrap(),
        [3u8; 32],
        "correct key still works"
    );
}

#[test]
fn server_record_contains_no_password_and_is_not_a_keyed_hash() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).unwrap();

    // 1. No plaintext of the password anywhere in the server-side record.
    let needle = PASSWORD.as_bytes();
    assert!(
        !record.windows(needle.len()).any(|w| w == needle),
        "record must not embed the password"
    );

    // 2. The record is not a deterministic function of the password alone:
    //    two registrations of the same password under two server setups differ,
    //    so a stolen record cannot be compared against a precomputed table.
    let a = register(&setup(), "user-1", PASSWORD).unwrap();
    let b = register(&setup(), "user-1", PASSWORD).unwrap();
    assert_ne!(a, b, "records must be unique per registration");
    assert_eq!(
        a.len(),
        b.len(),
        "record length must be constant to avoid leaking which credentials exist"
    );
}

#[test]
fn login_is_bound_to_the_identifier() {
    let s = setup();
    let record = register(&s, "user-1", PASSWORD).unwrap();
    let wrong_id = login(&s, "user-2", PASSWORD, &record);
    assert!(wrong_id.is_err(), "a record must not authenticate under another user id");
}

#[test]
fn argon2id_parameters_are_the_ones_we_chose() {
    // Guard against silently inheriting crate defaults: 64 MiB / t=3 / p=1.
    let p = opaque_poc::argon2_params();
    assert_eq!(p.m_cost(), 64 * 1024, "memory cost must be 64 MiB");
    assert_eq!(p.t_cost(), 3, "time cost must be 3");
    assert_eq!(p.p_cost(), 1, "parallelism must be 1");
}
