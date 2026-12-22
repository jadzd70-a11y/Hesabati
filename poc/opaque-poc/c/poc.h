/* C ABI surface of the OPAQUE PoC — the exact ABI `dart:ffi` binds to.
 * Kept in sync with the `#[no_mangle] extern "C"` functions in src/lib.rs. */
#ifndef OPAQUE_POC_H
#define OPAQUE_POC_H

#include <stddef.h>
#include <stdint.h>

#define POC_OK 0
#define POC_ERR (-1)
#define POC_WRONG_PASSWORD (-2)
#define POC_TAMPERED (-3)
#define POC_BUFFER_TOO_SMALL (-4)

#ifdef __cplusplus
extern "C" {
#endif

int32_t poc_register(const uint8_t *password, size_t password_len,
                     uint8_t *record_out, size_t record_cap,
                     size_t *record_len_out);

int32_t poc_login_export_key(const uint8_t *password, size_t password_len,
                             const uint8_t *record, size_t record_len,
                             uint8_t *export_key_out /* 64 bytes */);

int32_t poc_wrap_mk(const uint8_t *export_key, size_t export_key_len,
                    const uint8_t *mk /* 32 */, uint8_t *blob_out, size_t blob_cap,
                    size_t *blob_len_out);

int32_t poc_unwrap_mk(const uint8_t *export_key, size_t export_key_len,
                      const uint8_t *blob, size_t blob_len,
                      const uint8_t *expected_mk /* 32 */);

#ifdef __cplusplus
}
#endif

#endif /* OPAQUE_POC_H */
