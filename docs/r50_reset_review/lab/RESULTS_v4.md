# R50 — نتائج التشغيل الفعلي (PostgreSQL 16.2 محلي معزول)

الأمر: `python docs/r50_reset_review/lab/run_tests.py`
البيئة: pgserver (PostgreSQL 16.2) على /tmp/pgdata_r50 — قاعدة `hesabati_lab` تُنشأ من الصفر كل تشغيل.
لا اتصال بـSupabase. لا بيانات حقيقية: حسابات وهمية بنفس البنية.

```
PASS  T0 Hotmail baseline  ops=b276274e01d5… dev=768a49f0175a… key=bf1ee724cdc5…
PASS  MIGRATE Phase A v4 (local)  applied without error
PASS  T1 forged unregistered device rejected  new row violates row-level security policy for table "ops"
PASS  T2 real revoked device cannot upload  new row violates row-level security policy for table "ops"
PASS  T3 un-revoke refused outside rollback  device revocation is one-way (no authorized rollback token)
PASS  T4 replay returns same batch  batch=1f292124… deleted=1
PASS  T4b snapshot not overwritten  prev_state identical
PASS  T5 upload refused while locked  account is locked for financial reset; uploads are refused
PASS  T7 rollback restores devices  restored=3
PASS  T7b rollback restores ops  ops=1
PASS  T7c rollback clears lock  state=(False, None, None)
PASS  T8 Hotmail ops byte-identical  b276274e01d5…
PASS  T8b Hotmail devices byte-identical  768a49f0175a…
PASS  T8c Hotmail keyring byte-identical  bf1ee724cdc5…
PASS  T10 unlock_my_devices not callable  function public.unlock_my_devices(unknown) does not exist
PASS  T10b complete_my_reset rejects wrong request id  request id does not match the reset in progress
PASS  T10c complete_my_reset with matching id unlocks  lock=False
PASS  T6 below-floor HLC refused  new row violates row-level security policy for table "ops"
PASS  T11 concurrent upload blocks on missing-row race  blocked=True waited=1.50s err=account is locked for financial reset; uploads are refused
PASS  T12 replay after rollback creates no new batch  batches_in_archive=2 returned=1f292124…
PASS  T13 device registration locked during reset  device registration is locked for this account
PASS  T13b registration allowed after complete_my_reset  allowed=True
PASS  T14 Hotmail unchanged after all tests  130 ops, fp=b276274e01d5…

== 23/23 checks passed ==
```
