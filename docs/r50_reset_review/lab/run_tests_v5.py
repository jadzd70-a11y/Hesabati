#!/usr/bin/env python3
"""R50 Phase-A v5 — isolated PostgreSQL test harness.

Runs against a throw-away local cluster (never Supabase). Verifies the SQL in
../PHASE_A_v4.sql: RLS predicate, device lock, idempotency, rollback, Hotmail
immutability, missing-account_state race, and removal of the public unlock.
"""
import pathlib
import sys
import threading
import time
import traceback

import pgserver
import psycopg2

HOTMAIL = "11111111-1111-1111-1111-111111111111"
GMAIL = "22222222-2222-2222-2222-222222222222"
FRESH = "33333333-3333-3333-3333-333333333333"
CURRENT = "dev-a105cc61-4798-4eb1-aa36-2e8874c6ba66"
GMAIL_OTHERS = ["dev-fe935af5", "dev-a83851f5", "dev-ae5f8f9a", "dev-6913f0c0"]
HOTMAIL_DEVS = ["dev-h1", "dev-h2", "dev-h3"]

RESULTS = []


def rec(name, ok, detail=""):
    RESULTS.append((name, ok, detail))
    print(f"{'PASS' if ok else 'FAIL'}  {name}  {detail}")


def fp(cur, table_sql):
    cur.execute(table_sql)
    return cur.fetchone()[0]


def user_conn(uri, uid):
    c = psycopg2.connect(uri)
    c.autocommit = False
    cur = c.cursor()
    cur.execute("set role authenticated")
    cur.execute("select set_config('request.jwt.claims', %s, false)",
                (f'{{"sub":"{uid}","role":"authenticated"}}',))
    return c, cur


def expect_error(cur, sql, params=None):
    try:
        cur.execute(sql, params)
        return None
    except psycopg2.Error as exc:
        return str(exc).strip().splitlines()[0]


def main():
    here = pathlib.Path(__file__).parent
    base_sql = (here / "00_base.sql").read_text()
    phase_a = (here.parent / "PHASE_A_v5.sql").read_text()

    srv = pgserver.get_server("/tmp/pgdata_r50_v5", cleanup_mode=None)
    uri = srv.get_uri()

    admin = psycopg2.connect(uri)
    admin.autocommit = True
    ac = admin.cursor()
    ac.execute("drop database if exists hesabati_lab_v5")
    ac.execute("create database hesabati_lab_v5")
    ac.close()
    admin.close()

    uri = f"postgresql://postgres:@/hesabati_lab_v5?host={pathlib.Path('/tmp/pgdata_r50_v5')}"
    admin = psycopg2.connect(uri)
    admin.autocommit = True
    ac = admin.cursor()

    # ---- base + seed ----
    ac.execute(base_sql)
    ac.execute("insert into auth.users(id,email) values (%s,'j***@hotmail.com'),(%s,'j***@gmail.com')",
               (HOTMAIL, GMAIL))
    for d in HOTMAIL_DEVS:
        ac.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                   " values (%s,%s,'old','k')", (HOTMAIL, d))
    for d in [CURRENT] + GMAIL_OTHERS:
        ac.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                   " values (%s,%s,'phone','k')", (GMAIL, d))
    ac.execute("insert into keyrings values (%s,600000,1,'pw-h','rec-h'),(%s,600000,1,'pw-g','rec-g')",
               (HOTMAIL, GMAIL))
    for i in range(130):
        ac.execute("insert into ops(op_id,user_id,device_id,hlc,ciphertext,created_at)"
                   " values (%s,%s,%s,%s,%s, now() - interval '1 day')",
                   (f"h-{i:03d}", HOTMAIL, HOTMAIL_DEVS[i % 3],
                    f"17000000{i:05d}:000000:{HOTMAIL_DEVS[i % 3]}", f"ct-h-{i}"))
    ac.execute("insert into ops(op_id,user_id,device_id,hlc,ciphertext,created_at)"
               " values ('g-000',%s,%s,%s,'ct-g', now() - interval '2 days')",
               (GMAIL, CURRENT, f"1700000099999:000000:{CURRENT}"))

    # baseline fingerprints (values, not counts)
    ops_fp_sql = ("select md5(coalesce(string_agg(op_id||'|'||hlc||'|'||device_id||'|'||"
                  "coalesce(created_at::text,'')||'|'||md5(ciphertext),'||' order by op_id),''))"
                  " from ops where user_id = %s")
    dev_fp_sql = ("select md5(coalesce(string_agg(device_id||'|'||revoked::text||'|'||"
                  "coalesce(revoked_at::text,''),'||' order by device_id),''))"
                  " from devices where user_id = %s")
    key_fp_sql = ("select md5(coalesce(string_agg(key_version::text||'|'||iterations::text||'|'||"
                  "md5(wrapped_by_password)||'|'||md5(wrapped_by_recovery),'||'),''))"
                  " from keyrings where user_id = %s")
    ac.execute(ops_fp_sql, (HOTMAIL,)); h_ops0 = ac.fetchone()[0]
    ac.execute(dev_fp_sql, (HOTMAIL,)); h_dev0 = ac.fetchone()[0]
    ac.execute(key_fp_sql, (HOTMAIL,)); h_key0 = ac.fetchone()[0]
    rec("T0 Hotmail baseline", True, f"ops={h_ops0[:12]}… dev={h_dev0[:12]}… key={h_key0[:12]}…")

    # ---- apply Phase A v4 ----
    ac.execute(phase_a)
    rec("MIGRATE Phase A v5 (local)", True, "applied without error")

    # ---- T1 forged device ----
    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                           " values ('t1',%s,'dev-forged-not-registered','1799999999999:000000:x','x')",
                       (GMAIL,))
    c.rollback(); c.close()
    rec("T1 forged unregistered device rejected", err is not None, str(err))

    # ---- T2 real revoked device ----
    ac.execute("update devices set revoked=true, revoked_at=now(), updated_at=now()"
               " where user_id=%s and device_id=%s", (GMAIL, GMAIL_OTHERS[3]))
    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                           " values ('t2',%s,%s,'1799999999999:000001:x','x')",
                       (GMAIL, GMAIL_OTHERS[3]))
    c.rollback()
    err2 = expect_error(cur, "update devices set revoked=false where user_id=%s and device_id=%s",
                        (GMAIL, GMAIL_OTHERS[3]))
    c.rollback(); c.close()
    rec("T2 real revoked device cannot upload", err is not None, str(err))
    rec("T3 un-revoke refused outside rollback", err2 is not None, str(err2))

    # ---- T4 purge + idempotent replay ----
    req1 = "aaaaaaaa-0000-0000-0000-000000000001"
    floor = "1800000000000:000000:" + CURRENT
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req1))
    r1 = cur.fetchone()[0]
    c.commit()
    c.close()

    c, cur = user_conn(uri, GMAIL)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req1))
    r2 = cur.fetchone()[0]
    cur.execute("select prev_state from account_state where user_id=%s", (GMAIL,))
    snap1 = cur.fetchone()[0]
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req1))
    cur.fetchone()
    cur.execute("select prev_state from account_state where user_id=%s", (GMAIL,))
    snap2 = cur.fetchone()[0]
    c.commit(); c.close()
    rec("T4 replay returns same batch", r1["batch"] == r2["batch"] and r2.get("idempotent") is True,
        f"batch={r1['batch'][:8]}… deleted={r1['deleted']}")
    rec("T4b snapshot not overwritten", snap1 == snap2, "prev_state identical")

    # ---- T5 upload while locked ----
    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                           " values ('t5',%s,%s,'1899999999999:000000:x','x')", (GMAIL, CURRENT))
    rec("T5 upload refused while locked", err is not None, str(err))
    c.rollback()
    c.close()

    # ---- T7 rollback restores everything ----
    ac.execute("select %s", (0,))
    ac.execute(dev_fp_sql, (GMAIL,)); g_dev_locked = ac.fetchone()[0]
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select ops_reset_rollback(null)")
    rb = cur.fetchone()[0]
    c.commit(); c.close()
    ac.execute(dev_fp_sql, (GMAIL,)); g_dev_after = ac.fetchone()[0]
    ac.execute("select count(*) from ops where user_id=%s", (GMAIL,)); g_ops = ac.fetchone()[0]
    ac.execute("select device_lock, archive_batch, prev_state from account_state where user_id=%s",
               (GMAIL,)); st = ac.fetchone()
    rec("T7 rollback restores devices", g_dev_locked != g_dev_after and rb["restored_devices"] >= 3,
        f"restored={rb['restored_devices']}")
    rec("T7b rollback restores ops", g_ops == 1, f"ops={g_ops}")
    rec("T7c rollback clears lock", st[0] is False and st[1] is None, f"state={st}")

    # ---- T8 Hotmail untouched (values) ----
    ac.execute(ops_fp_sql, (HOTMAIL,)); h_ops1 = ac.fetchone()[0]
    ac.execute(dev_fp_sql, (HOTMAIL,)); h_dev1 = ac.fetchone()[0]
    ac.execute(key_fp_sql, (HOTMAIL,)); h_key1 = ac.fetchone()[0]
    rec("T8 Hotmail ops byte-identical", h_ops0 == h_ops1, h_ops1[:12] + "…")
    rec("T8b Hotmail devices byte-identical", h_dev0 == h_dev1, h_dev1[:12] + "…")
    rec("T8c Hotmail keyring byte-identical", h_key0 == h_key1, h_key1[:12] + "…")

    # ---- T10 public unlock removed ----
    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "select public.unlock_my_devices(%s)", (CURRENT,))
    c.close()
    rec("T10 unlock_my_devices not callable", err is not None, str(err))

    req2 = "aaaaaaaa-0000-0000-0000-000000000002"
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req2))
    cur.fetchone(); c.commit(); c.close()

    # T10b: wrong request id must NOT unlock
    c, cur = user_conn(uri, GMAIL)
    err_wrong = expect_error(cur, "select complete_my_reset(%s)",
                             ("bbbbbbbb-0000-0000-0000-000000000009",))
    c.rollback(); c.close()
    ac.execute("select device_lock from account_state where user_id=%s", (GMAIL,))
    still_locked = ac.fetchone()[0]
    rec("T10b complete_my_reset rejects wrong request id",
        err_wrong is not None and "does not match" in str(err_wrong) and still_locked,
        str(err_wrong))

    # ---- T10c complete_my_reset with matching id opens lock ----
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select complete_my_reset(%s)", (req2,))
    ok = cur.fetchone()[0]; c.commit(); c.close()
    ac.execute("select device_lock from account_state where user_id=%s", (GMAIL,)); lock = ac.fetchone()[0]
    rec("T10c complete_my_reset with matching id unlocks", ok is True and lock is False, f"lock={lock}")

    # ---- T6 below-floor HLC refused on an UNLOCKED account (RLS floor) ----
    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                           " values ('t6',%s,%s,'0000000000001:000000:old','x')", (GMAIL, CURRENT))
    c.rollback(); c.close()
    rec("T6 below-floor HLC refused", err is not None and "row-level security" in str(err), str(err))

    # ---- T11 race: first reset vs upload, no account_state row (2 connections) ----
    ac.execute("insert into auth.users(id,email) values (%s,'c@example.test')", (FRESH,))
    ac.execute("delete from account_state where user_id=%s", (FRESH,))  # legacy account: no row
    ac.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
               " values (%s,'dev-c1','phone','k')", (FRESH,))

    ca, cura = user_conn(uri, FRESH)
    cura.execute("select purge_my_ops(%s,'dev-c1',%s)",
                 ("1900000000000:000000:dev-c1", "cccccccc-0000-0000-0000-000000000001"))
    # A holds the account_state row lock; transaction stays open.
    outcome = {}

    def uploader():
        try:
            cb, curb = user_conn(uri, FRESH)
            t0 = time.time()
            curb.execute("insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                         " values ('t11',%s,'dev-c1','1911111111111:000000:c','x')", (FRESH,))
            cb.commit(); cb.close()
            outcome["committed"] = True
            outcome["waited"] = time.time() - t0
            outcome["err"] = None
        except psycopg2.Error as exc:
            outcome["committed"] = False
            outcome["err"] = str(exc).strip().splitlines()[0]
            outcome["waited"] = time.time() - t0

    th = threading.Thread(target=uploader)
    th.start()
    time.sleep(1.5)
    blocked = th.is_alive()
    ca.commit(); ca.close()
    th.join(timeout=15)
    rec("T11 concurrent upload blocks on missing-row race", blocked and outcome.get("committed") is False,
        f"blocked={blocked} waited={outcome.get('waited'):.2f}s err={outcome.get('err')}")

    # ---- T12 idempotency AFTER rollback (persistent request log) ----
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req1))
    r3 = cur.fetchone()[0]; c.commit(); c.close()
    ac.execute("select count(distinct batch) from ops_archive where user_id=%s", (GMAIL,))
    batches = ac.fetchone()[0]
    rec("T12 replay after rollback creates no new batch",
        r3["batch"] == r1["batch"] and r3.get("idempotent") is True,
        f"batches_in_archive={batches} returned={r3['batch'][:8]}…")

    # ---- T13 new device registration blocked while locked, allowed after complete ----
    req4 = "aaaaaaaa-0000-0000-0000-000000000004"
    c, cur = user_conn(uri, GMAIL)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req4))
    cur.fetchone(); c.commit(); c.close()

    c, cur = user_conn(uri, GMAIL)
    err = expect_error(cur, "insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                           " values (%s,'dev-new-phone','new','k')", (GMAIL,))
    c.rollback(); c.close()

    c, cur = user_conn(uri, GMAIL)
    cur.execute("select complete_my_reset(%s)", (req4,)); cur.fetchone()
    try:
        cur.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                    " values (%s,'dev-new-phone','new','k')", (GMAIL,))
        allowed = True
    except psycopg2.Error:
        allowed = False
    c.commit(); c.close()
    rec("T13 device registration locked during reset", err is not None, str(err))
    rec("T13b registration allowed after complete_my_reset", allowed, f"allowed={allowed}")


    # ================= v5 tests =================
    G5 = "55555555-5555-5555-5555-555555555555"
    D5 = "66666666-6666-6666-6666-666666666666"
    ac.execute("insert into auth.users(id,email) values (%s,'g5@example.test'),(%s,'d5@example.test')",
               (G5, D5))
    for d in [CURRENT] + GMAIL_OTHERS:
        ac.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                   " values (%s,%s,'phone','k')", (G5, d))
    ac.execute("insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
               " values ('g5-1',%s,%s,%s,'ct')",
               (G5, CURRENT, f"1750000000000:000000:{CURRENT}"))

    # ---- T15 device registration race against a reset start ----
    ac.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
               " values (%s,'dev-d1','phone','k')", (D5,))
    ac.execute("delete from account_state where user_id=%s", (D5,))   # legacy: no row
    ca, cura = user_conn(uri, D5)
    cura.execute("select purge_my_ops(%s,'dev-d1',%s)",
                 ("1950000000000:000000:dev-d1", "dddddddd-0000-0000-0000-000000000001"))
    out2 = {}

    def registrar():
        try:
            cb, curb = user_conn(uri, D5)
            t0 = time.time()
            curb.execute("insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                         " values (%s,'dev-d2-new','phone','k')", (D5,))
            cb.commit(); cb.close()
            out2["ok"] = True
        except psycopg2.Error as exc:
            out2["ok"] = False
            out2["err"] = str(exc).strip().splitlines()[0]
        out2["waited"] = time.time() - t0

    th2 = threading.Thread(target=registrar); th2.start()
    time.sleep(1.5)
    blocked2 = th2.is_alive()
    ca.commit(); ca.close()
    th2.join(timeout=15)
    rec("T15 device registration blocks during reset start",
        blocked2 and out2.get("ok") is False,
        f"blocked={blocked2} waited={out2.get('waited'):.2f}s err={out2.get('err')}")

    # ---- T16 rollback refused after complete_my_reset ----
    req7 = "eeeeeeee-0000-0000-0000-000000000007"
    c, cur = user_conn(uri, G5)
    cur.execute("select purge_my_ops(%s,%s,%s)", (floor, CURRENT, req7))
    purge7 = cur.fetchone()[0]; c.commit(); c.close()
    c, cur = user_conn(uri, G5)
    cur.execute("select complete_my_reset(%s)", (req7,)); cur.fetchone(); c.commit(); c.close()
    c, cur = user_conn(uri, G5)
    err_rb = expect_error(cur, "select ops_reset_rollback(null)")
    c.rollback(); c.close()
    ac.execute("select count(*) from ops where user_id=%s", (G5,)); g5_ops = ac.fetchone()[0]
    ac.execute("select count(*) from devices where user_id=%s and revoked=false", (G5,)); g5_active = ac.fetchone()[0]
    rec("T16 rollback refused after completion",
        err_rb is not None and "already completed" in str(err_rb),
        str(err_rb))
    rec("T16b no operations restored", g5_ops == 0, f"ops={g5_ops} (purged {purge7['deleted']})")

    # ---- T17 only the current device stays active ----
    ac.execute("select device_id, revoked from devices where user_id=%s order by device_id", (G5,))
    rows = ac.fetchall()
    others = [d for d, rev in rows if d != CURRENT]
    active_only_current = (g5_active == 1) and all(
        rev for d, rev in rows if d != CURRENT)
    rec("T17 only current device active", active_only_current,
        f"active={g5_active} others_revoked={len(others)}")

    blocked_all = True
    details = []
    for d in others:
        c, cur = user_conn(uri, G5)
        e1 = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                               " values (%s,%s,%s,%s,'x')",
                          (f"t17-{d}", G5, d, f"1960000000000:000000:{d}"))
        c.rollback()
        e2 = expect_error(cur, "update devices set revoked=false where user_id=%s and device_id=%s",
                          (G5, d))
        c.rollback()
        e3 = expect_error(cur, "insert into devices(user_id,device_id,device_name,wrapped_master_key)"
                               " values (%s,%s,'again','k')"
                               " on conflict (user_id,device_id) do update"
                               " set revoked=false, updated_at=now()", (G5, d))
        c.rollback(); c.close()
        if not (e1 and e2 and e3):
            blocked_all = False
            details.append(d)
    rec("T17b old devices cannot upload/re-activate/re-register", blocked_all,
        f"checked={len(others)} failed={details}")

    c, cur = user_conn(uri, G5)
    ok_cur = expect_error(cur, "insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
                               " values ('t17-cur',%s,%s,%s,'x')",
                          (G5, CURRENT, f"1970000000000:000000:{CURRENT}")) is None
    c.commit(); c.close()
    rec("T17c current device can still upload", ok_cur, f"ok={ok_cur}")

    # ---- compat: the exact queries the installed app issues ----
    F5 = "77777777-7777-7777-7777-777777777777"
    ac.execute("insert into auth.users(id,email) values (%s,'f5@example.test')", (F5,))
    c, cur = user_conn(uri, F5)
    upsert_device = ("insert into devices(user_id,device_id,device_name,wrapped_master_key,revoked,updated_at)"
                     " values (%s,%s,'phone','k',false,now())"
                     " on conflict (user_id,device_id) do update set"
                     " device_name=excluded.device_name,"
                     " wrapped_master_key=excluded.wrapped_master_key,"
                     " revoked=false, updated_at=excluded.updated_at")
    e = expect_error(cur, upsert_device, (F5, "dev-f1"))
    c.commit()
    e2 = expect_error(cur, upsert_device, (F5, "dev-f1"))   # second registration (update path)
    c.commit()
    rec("T18 registerDevice upsert works", e is None and e2 is None, f"insert={e} update={e2}")

    e = expect_error(cur, upsert_device, (F5, "dev-f2")); c.commit()
    e = expect_error(cur, "update devices set revoked=true, revoked_at=now()"
                          " where user_id=%s and device_id='dev-f2'", (F5,))
    c.commit()
    rec("T19 revokeDevice patch works", e is None, str(e))

    cur.execute("select * from devices where user_id=%s order by updated_at desc", (F5,))
    listed = len(cur.fetchall()); c.commit()
    rec("T20 listDevices select works", listed == 2, f"rows={listed}")

    push = ("insert into ops(op_id,user_id,device_id,hlc,ciphertext)"
            " values (%s,%s,'dev-f1',%s,'ct') on conflict (op_id) do nothing")
    e = expect_error(cur, push, ("f-p1", F5, "1810000000000:000000:dev-f1")); c.commit()
    e2 = expect_error(cur, push, ("f-p1", F5, "1810000000000:000000:dev-f1")); c.commit()
    cur.execute("select count(*) from ops where user_id=%s", (F5,)); n_push = cur.fetchone()[0]
    c.commit()
    rec("T21 pushOps ignore-duplicates works (idempotent)", e is None and e2 is None and n_push == 1,
        f"rows={n_push}")

    cur.execute("select op_id from ops where user_id=%s and hlc > %s order by hlc limit 50",
                (F5, "1800000000000:000000:x"))
    pulled = len(cur.fetchall()); c.commit(); c.close()
    rec("T22 pull (hlc gt) works", pulled == 1, f"rows={pulled}")

    # ---- final Hotmail check after every destructive test ----
    ac.execute(ops_fp_sql, (HOTMAIL,)); h_ops2 = ac.fetchone()[0]
    ac.execute(dev_fp_sql, (HOTMAIL,)); h_dev2 = ac.fetchone()[0]
    ac.execute(key_fp_sql, (HOTMAIL,)); h_key2 = ac.fetchone()[0]
    ac.execute("select count(*) from ops where user_id=%s", (HOTMAIL,)); h_n = ac.fetchone()[0]
    rec("T14 Hotmail unchanged after all tests",
        h_ops0 == h_ops2 and h_dev0 == h_dev2 and h_key0 == h_key2 and h_n == 130,
        f"130 ops, fp={h_ops2[:12]}…")

    admin.close()

    passed = sum(1 for _, ok, _ in RESULTS if ok)
    total = len(RESULTS)
    print(f"\n== {passed}/{total} checks passed ==")
    return 0 if passed == total else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        traceback.print_exc()
        sys.exit(2)
