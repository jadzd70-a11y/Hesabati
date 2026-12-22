-- =====================================================================
-- R50 — الاختبار الذاتي v3 — كل شيء داخل BEGIN … ROLLBACK (لا أثر)
-- يُنفَّذ فقط بعد تنفيذ المرحلة (أ) وبعد موافقة صريحة.
--
-- قبل التشغيل: استبدل <UID> بمعرّف حساب Gmail، و<DEV> بمعرّف جهازك.
-- كل بند يفشل برسالة صريحة إذا لم يتحقق.
-- =====================================================================
begin;

select set_config('request.jwt.claims',
                  json_build_object('sub', '<UID>', 'role', 'authenticated')::text, true);
set local role authenticated;

-- ---------- مساعدات: بصمات بالقيم ----------
create or replace function pg_temp.fp_ops(p_uid uuid) returns text
language sql as $$
  select md5(coalesce(string_agg(o.op_id||'|'||o.hlc||'|'||o.device_id||'|'||
           coalesce(o.created_at::text,'')||'|'||md5(o.ciphertext), '||' order by o.op_id),''))
  from public.ops o where o.user_id = p_uid $$;

create or replace function pg_temp.fp_dev(p_uid uuid) returns text
language sql as $$
  select md5(coalesce(string_agg(d.device_id||'|'||d.revoked::text||'|'||
           coalesce(d.revoked_at::text,''), '||' order by d.device_id),''))
  from public.devices d where d.user_id = p_uid $$;

create or replace function pg_temp.fp_key(p_uid uuid) returns text
language sql as $$
  select md5(coalesce(string_agg(k.key_version::text||'|'||k.iterations::text||'|'||
           md5(k.wrapped_by_password)||'|'||md5(k.wrapped_by_recovery), '||'),''))
  from public.keyrings k where k.user_id = p_uid $$;

-- ---------- 0) بصمات Hotmail قبل ----------
create temp table h_before as
select (select id from auth.users where email ilike '%@hotmail.com') as uid,
       (select count(*) from public.ops o where o.user_id =
          (select id from auth.users where email ilike '%@hotmail.com')) as n_ops;

create temp table h_fp_before as
select pg_temp.fp_ops((select id from auth.users where email ilike '%@hotmail.com')) as ops_fp,
       pg_temp.fp_dev((select id from auth.users where email ilike '%@hotmail.com')) as dev_fp,
       pg_temp.fp_key((select id from auth.users where email ilike '%@hotmail.com')) as key_fp;

do $$
declare b record;
begin
  select * into b from h_fp_before;
  if b.ops_fp is distinct from 'cfdde7558d7071202900dbecb33c4f69' then
    raise exception 'FAIL baseline: hotmail ops fingerprint changed unexpectedly (%)', b.ops_fp;
  end if;
  if b.dev_fp is distinct from 'c24c9f5ecc637d567d5953d00618b358' then
    raise exception 'FAIL baseline: hotmail devices fingerprint (%)', b.dev_fp;
  end if;
  if b.key_fp is distinct from '90f4d63e3ca1ffefe046fbc5717ae471' then
    raise exception 'FAIL baseline: hotmail keyring fingerprint (%)', b.key_fp;
  end if;
  raise notice 'T0 PASS: Hotmail baseline matches (130 ops / 3 devices / keyring)';
end $$;

-- ---------- T1) جهاز مزوّر (غير مسجل) لا يمرر عملية ----------
do $$
declare uid uuid := '<UID>'::uuid; ok boolean := false;
begin
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-forged', uid, 'dev-forged-not-registered',
            '9999999999999:000000:forged', 'x');
  exception when insufficient_privilege or others then ok := true;
  end;
  if not ok then raise exception 'FAIL T1: forged device_id was accepted'; end if;
  raise notice 'T1 PASS: forged unregistered device_id rejected by RLS';
end $$;

-- ---------- T2) جهاز ملغى **حقيقي** (صف فعلي، ثم يُلغى داخل المعاملة) ----------
do $$
declare uid uuid := '<UID>'::uuid; dev text; ok boolean := false;
begin
  select d.device_id into dev from public.devices d
   where d.user_id = uid and d.device_id <> '<DEV>' and d.revoked = false
   limit 1;
  if dev is null then
    raise exception 'FAIL T2: no real secondary device found for this account';
  end if;
  update public.devices set revoked = true, revoked_at = now(), updated_at = now()
   where user_id = uid and device_id = dev;
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-revoked', uid, dev, '9999999999999:000100:revoked', 'x');
  exception when others then ok := true;
  end;
  if not ok then raise exception 'FAIL T2: revoked real device % uploaded', dev; end if;
  raise notice 'T2 PASS: real revoked device % rejected', dev;
end $$;

-- ---------- T3) فك الإلغاء بدون ترخيص مرفوض ----------
do $$
declare uid uuid := '<UID>'::uuid; ok boolean := false;
begin
  begin
    update public.devices set revoked = false where user_id = uid and revoked = true;
  exception when others then ok := true;
  end;
  if not ok then raise exception 'FAIL T3: un-revoke succeeded without rollback token'; end if;
  raise notice 'T3 PASS: un-revoke refused outside ops_reset_rollback';
end $$;

-- ---------- T4) التصفير + idempotency ----------
create temp table r1 as
select public.purge_my_ops('9999999999999:000200:selftest', '<DEV>',
                           '11111111-1111-1111-1111-111111111111'::uuid) as res;

do $$
declare a jsonb; b jsonb; s1 jsonb; s2 jsonb;
begin
  a := (select res from r1);
  -- إعادة نفس الطلب (محاكاة ضياع الرد)
  b := public.purge_my_ops('9999999999999:000200:selftest', '<DEV>',
                           '11111111-1111-1111-1111-111111111111'::uuid);
  if (b->>'batch') is distinct from (a->>'batch') then
    raise exception 'FAIL T4: second call created a new batch (% vs %)', a->>'batch', b->>'batch';
  end if;
  if coalesce((b->>'idempotent')::boolean,false) is not true then
    raise exception 'FAIL T4: idempotency flag missing';
  end if;
  select prev_state into s1 from public.account_state where user_id = '<UID>'::uuid;
  perform public.purge_my_ops('9999999999999:000200:selftest', '<DEV>',
                              '11111111-1111-1111-1111-111111111111'::uuid);
  select prev_state into s2 from public.account_state where user_id = '<UID>'::uuid;
  if s1::text is distinct from s2::text then
    raise exception 'FAIL T4: prev_state was overwritten on retry';
  end if;
  raise notice 'T4 PASS: retry returned same batch % and identical snapshot', a->>'batch';
end $$;

-- ---------- T5) القفل يمنع الرفع بعد التصفير ----------
do $$
declare uid uuid := '<UID>'::uuid; ok boolean := false;
begin
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-locked', uid, '<DEV>', '9999999999999:000300:locked', 'x');
  exception when others then ok := true;
  end;
  if not ok then raise exception 'FAIL T5: upload succeeded while account locked'; end if;
  raise notice 'T5 PASS: upload refused while locked (device_lock)';
end $$;

-- ---------- T6) HLC تحت الأرضية مرفوضة ----------
do $$
declare uid uuid := '<UID>'::uuid; ok boolean := false;
begin
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-old', uid, '<DEV>', '0000000000001:000000:old', 'x');
  exception when others then ok := true;
  end;
  if not ok then raise exception 'FAIL T6: below-floor HLC accepted'; end if;
  raise notice 'T6 PASS: below-floor upload refused';
end $$;

-- ---------- T7) التراجع يعيد الأجهزة والحالة ----------
do $$
declare uid uuid := '<UID>'::uuid; before text; after text; r jsonb; st record;
begin
  select pg_temp.fp_dev(uid) into before;
  r := public.ops_reset_rollback(null);
  select pg_temp.fp_dev(uid) into after;
  if after is distinct from before then
    raise exception 'FAIL T7: device state not restored (%, %)', before, after;
  end if;
  select * into st from public.account_state where user_id = uid;
  if found and (st.device_lock or st.archive_batch is not null) then
    raise exception 'FAIL T7: account_state not restored';
  end if;
  raise notice 'T7 PASS: rollback restored devices (%) and account state; %', after, r::text;
end $$;

-- ---------- T8) Hotmail بعد: يجب أن يطابق تماماً ----------
do $$
declare b record; a record;
begin
  select * into b from h_fp_before;
  select pg_temp.fp_ops((select id from auth.users where email ilike '%@hotmail.com')),
         pg_temp.fp_dev((select id from auth.users where email ilike '%@hotmail.com')),
         pg_temp.fp_key((select id from auth.users where email ilike '%@hotmail.com'))
    into a;
  if a.fp_ops is distinct from b.ops_fp then
    raise exception 'FAIL T8: Hotmail ops changed (% → %)', b.ops_fp, a.fp_ops;
  end if;
  if a.fp_dev is distinct from b.dev_fp then
    raise exception 'FAIL T8: Hotmail devices changed (% → %)', b.dev_fp, a.fp_dev;
  end if;
  if a.fp_key is distinct from b.key_fp then
    raise exception 'FAIL T8: Hotmail keyring changed (% → %)', b.key_fp, a.fp_key;
  end if;
  raise notice 'T8 PASS: Hotmail untouched (ops/devices/keyring byte-identical)';
end $$;

rollback;

-- =====================================================================
-- T9) التزامن — يحتاج **اتصالين** (لا يعمل في سكربت واحد):
--
--   الجلسة 1:  begin;
--              select public.purge_my_ops('...:t9','<DEV>','<uuid>', 3000);
--              -- ينام 3 ثوانٍ داخل الدالة والقفل مأخوذ
--
--   الجلسة 2 (خلال النوم):
--              insert into public.ops(...) values (...);
--              -- المتوقع: ينتظر ثم يفشل
--              --   ERROR: account is locked for financial reset; uploads are refused
--
--   ثم: rollback; في الجلسة 1.
--
-- هذا هو الاختبار الوحيد الذي لا يمكن تشغيله في سكربت واحد، ويجب تنفيذه يدوياً.
-- =====================================================================
