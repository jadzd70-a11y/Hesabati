/* Proves the exported C ABI works end to end when driven from foreign code —
 * the same calling convention Flutter's `dart:ffi` uses. If this passes, the
 * binding layer is a mechanical step, not an unknown.
 *
 * Build & run (host):
 *   cargo build --release
 *   cc -I c c/ffi_smoke.c -L target/release -lopaque_poc -o /tmp/ffi_smoke
 *   LD_LIBRARY_PATH=target/release /tmp/ffi_smoke
 */
#include <stdio.h>
#include <string.h>

#include "poc.h"

static int failures = 0;

static void check(const char *name, int ok) {
    printf("%-46s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) failures++;
}

int main(void) {
    const char *password = "correct horse battery staple 2027!";
    uint8_t record[512];
    size_t record_len = 0;
    uint8_t ek1[32] = {0}, ek2[32] = {0};
    uint8_t salt[16];
    uint8_t mk[32], expected[32];
    uint8_t blob[256];
    size_t blob_len = 0;

    memset(salt, 0x11, sizeof salt);
    memset(mk, 0x42, sizeof mk);
    memcpy(expected, mk, 32);

    int rc = poc_register((const uint8_t *)password, strlen(password), record,
                          sizeof record, &record_len);
    check("register via C ABI", rc == POC_OK && record_len > 0);

    rc = poc_login_export_key((const uint8_t *)password, strlen(password), record,
                              record_len, ek1);
    check("login yields export key", rc == POC_OK);

    rc = poc_wrap_mk(ek1, salt, mk, blob, sizeof blob, &blob_len);
    check("wrap master key", rc == POC_OK && blob_len > 32);

    rc = poc_login_export_key((const uint8_t *)password, strlen(password), record,
                              record_len, ek2);
    check("second login (new device) succeeds", rc == POC_OK);
    check("export key is stable across logins", memcmp(ek1, ek2, 32) == 0);

    rc = poc_unwrap_mk(ek2, blob, blob_len, expected);
    check("unwrap master key on new device", rc == POC_OK);

    rc = poc_login_export_key((const uint8_t *)"wrong password", 14, record,
                              record_len, ek1);
    check("wrong password rejected", rc == POC_WRONG_PASSWORD);

    blob[blob_len - 1] ^= 0x01;
    rc = poc_unwrap_mk(ek2, blob, blob_len, expected);
    check("tampered blob rejected", rc == POC_TAMPERED);

    printf("\n%s\n", failures == 0 ? "FFI SMOKE: ALL PASS" : "FFI SMOKE: FAILURES");
    return failures == 0 ? 0 : 1;
}
