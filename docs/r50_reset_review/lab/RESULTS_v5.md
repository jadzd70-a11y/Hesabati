# R50 — v5 — نتائج التشغيل الفعلي (PostgreSQL 16.2 محلي معزول)

الأمر: `python docs/r50_reset_review/lab/run_tests_v5.py`
قاعدة `hesabati_lab_v5` تُنشأ من الصفر كل تشغيل على /tmp/pgdata_r50_v5. لا اتصال بـSupabase ولا بيانات حقيقية.

```
PASS  T0 Hotmail baseline  ops=4610f77b4be8… dev=768a49f0175a… key=bf1ee724cdc5…
PASS  MIGRATE Phase A v5 (local)  applied without error
PASS  T1 forged unregistered device rejected  new row violates row-level security policy for table "ops"
PASS  T2 real revoked device cannot upload  new row violates row-level security policy for table "ops"
PASS  T3 un-revoke refused outside rollback  device revocation is one-way (no authorized rollback token)
PASS  T4 replay returns same batch  batch=5517d7a9… deleted=1
PASS  T4b snapshot not overwritten  prev_state identical
PASS  T5 upload refused while locked  account is locked for financial reset; uploads are refused
PASS  T7 rollback restores devices  restored=3
PASS  T7b rollback restores ops  ops=1
PASS  T7c rollback clears lock  state=(False, None, None)
PASS  T8 Hotmail ops byte-identical  4610f77b4be8…
PASS  T8b Hotmail devices byte-identical  768a49f0175a…
PASS  T8c Hotmail keyring byte-identical  bf1ee724cdc5…
PASS  T10 unlock_my_devices not callable  function public.unlock_my_devices(unknown) does not exist
PASS  T10b complete_my_reset rejects wrong request id  request id does not match the reset in progress
PASS  T10c complete_my_reset with matching id unlocks  lock=False
PASS  T6 below-floor HLC refused  new row violates row-level security policy for table "ops"
PASS  T11 concurrent upload blocks on missing-row race  blocked=True waited=1.50s err=account is locked for financial reset; uploads are refused
PASS  T12 replay after rollback creates no new batch  batches_in_archive=2 returned=5517d7a9…
PASS  T13 device registration locked during reset  device registration is locked for this account
PASS  T13b registration allowed after complete_my_reset  allowed=True
PASS  T15 device registration blocks during reset start  blocked=True waited=1.50s err=device registration is locked for this account
PASS  T16 rollback refused after completion  reset already completed; rollback is only available while a reset is in progress
PASS  T16b no operations restored  ops=0 (purged 1)
PASS  T17 only current device active  active=1 others_revoked=4
PASS  T17b old devices cannot upload/re-activate/re-register  checked=4 failed=[]
PASS  T17c current device can still upload  ok=True
PASS  T18 registerDevice upsert works  insert=None update=None
PASS  T19 revokeDevice patch works  None
PASS  T20 listDevices select works  rows=2
PASS  T21 pushOps ignore-duplicates works (idempotent)  rows=1
PASS  T22 pull (hlc gt) works  rows=1
PASS  T14 Hotmail unchanged after all tests  130 ops, fp=4610f77b4be8…

== 34/34 checks passed ==
```
