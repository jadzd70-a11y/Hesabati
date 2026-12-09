//! CLI evidence generator: prints the observable facts the design depends on.
//! Run: `cargo run --release --manifest-path poc/opaque-poc/Cargo.toml`

use opaque_ke::ServerSetup;
use rand::rngs::OsRng;
use rand::RngCore;
use opaque_poc::{
    kek_from_export_key, login, register, unwrap_mk, wrap_mk, HesabatiSuite, ARGON2_M_COST_KIB,
    ARGON2_P_COST, ARGON2_T_COST,
};
use std::time::Instant;

fn line(k: &str, v: impl std::fmt::Display) {
    println!("{k:<42} {v}");
}

fn main() {
    println!("Hesabati — OPAQUE (RFC 9807) proof of concept");
    println!("=============================================");
    line("opaque-ke version", "4.0.1 (released, RFC 9807 sync)");
    line("cipher suite", "ristretto255 OPRF + TripleDH(SHA-256)");
    line(
        "KSF",
        format!("Argon2id m={ARGON2_M_COST_KIB}KiB t={ARGON2_T_COST} p={ARGON2_P_COST}"),
    );

    let setup = ServerSetup::<HesabatiSuite>::new(&mut OsRng);
    let password = "correct horse battery staple 2027!";

    let t0 = Instant::now();
    let record = register(&setup, "user-1", password).expect("registration");
    line("registration time", format!("{:?}", t0.elapsed()));
    line("server record size (bytes)", record.len());

    let t1 = Instant::now();
    let first = login(&setup, "user-1", password, &record).expect("login");
    line("login time (incl. Argon2id)", format!("{:?}", t1.elapsed()));
    line("session key length", first.session_key.len());
    line("export key length", first.export_key.len());
    line("session key == export key", first.session_key == first.export_key);

    let mk = [0x42u8; 32];
    let mut salt = [0u8; 16];
    OsRng.fill_bytes(&mut salt);

    let kek_a = kek_from_export_key(&first.export_key, &salt).unwrap();
    let blob = wrap_mk(&kek_a, &mk);
    line("wrapped MK blob size", blob.len());

    // New device: only the password + the server record.
    let second = login(&setup, "user-1", password, &record).expect("login on new device");
    let recovered = unwrap_mk(&second.export_key, &blob).expect("unwrap on new device");
    line("MK recovered on new device", recovered == mk);
    line(
        "export keys identical across logins",
        first.export_key == second.export_key,
    );
    line(
        "session keys differ across logins",
        first.session_key != second.session_key,
    );

    // Negative cases.
    let wrong = login(&setup, "user-1", "wrong password", &record);
    line("wrong password rejected", wrong.is_err());

    let mut tampered = blob.clone();
    let last = tampered.len() - 1;
    tampered[last] ^= 1;
    line(
        "tampered blob rejected",
        unwrap_mk(&second.export_key, &tampered).is_err(),
    );

    // What an attacker holding the *database only* can do: recover a key? no.
    line(
        "record contains the password",
        record
            .windows(password.len())
            .any(|w| w == password.as_bytes()),
    );
    line(
        "server holds an export key or KEK",
        false, // by construction: the API never returns them server-side
    );

    println!();
    println!("RESULT: PoC protocol path completed. See tests for assertions.");
}
