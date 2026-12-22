-- =====================================================================
-- R50 — اختبار ذاتي للخادم (لا يترك أثراً: كل شيء داخل BEGIN … ROLLBACK)
-- **يُنفَّذ فقط بعد تنفيذ المرحلة أ وبعد موافقتك.**
--
-- طريقة التشغيل في Supabase → SQL Editor:
--   1) ضع معرّف حساب Gmail مكان :uid و معرّف جهازك مكان :dev
--      (معرّف الجهاز: dev-a105cc61-4798-4eb1-aa36-2e8874c6ba66)
--   2) شغّل السكربت كاملاً. سيُطبع PASS/FAIL لكل بند ثم يُلغى كل شيء.
-- =====================================================================
begin;

-- محاكاة جلسة المستخدم (كما يفعل PostgREST)
select set_config('request.jwt.claims',
                  json_build_object('sub', '<UID_HERE>', 'role', 'authenticated')::text, true);
set local role authenticated;

-- ---------- 0) بصمات Hotmail قبل أي شيء (قيم لا أعداد) ----------
select 'T0-before' as test,
       (select count(*) from public.ops o
         where o.user_id = (select id from auth.users where email ilike '%@hotmail.com')) as hotmail_ops,
       (select md5(coalesce(string_agg(o.op_id||'|'||o.hlc||'|'||o.device_id||'|'||md5(o.ciphertext),'||' order by o.op_id),''))
          from public.ops o
         where o.user_id = (select id from auth.users where email ilike '%@hotmail.com')) as hotmail_ops_fp;

-- الحالة المتوقعة (مسجّلة قبل التنفيذ):
--   hotmail_ops = 130
--   hotmail_ops_fp = cfdde7558d7071202900dbecb33c4f69
--   hotmail_devices_fp = c24c9f5ecc637d567d5953d00618b358  (3 أجهزة)
--   hotmail_keyring_fp = 90f4d63e3ca1ffefe046fbc5717ae471

-- ---------- T1) جهاز ملغى لا يستطيع الرفع ----------
do $$
declare uid uuid := '<UID_HERE>'::uuid; ok boolean := false;
begin
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-revoked', uid, 'dev-revoked-test', '9999999999999:000000:x', 'x');
  exception when others then ok := true;
  end;
  raise notice 'T1 revoked device upload rejected: %', case when ok then 'PASS' else 'FAIL' end;
end $$;

-- ---------- T2) أثناء القفل لا رفع حتى من جهاز نشط ----------
-- (يُجرَّب بعد استدعاء purge_my_ops داخل نفس المعاملة)
do $$
declare uid uuid := '<UID_HERE>'::uuid; dev text := '<DEV_HERE>'; ok boolean := false;
begin
  perform public.purge_my_ops('9999999999999:000000:selftest', dev);
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-locked', uid, dev, '9999999999999:000100:selftest', 'x');
  exception when others then ok := true;
  end;
  raise notice 'T2 upload while locked rejected: %', case when ok then 'PASS' else 'FAIL' end;
end $$;

-- ---------- T3) HLC أقدم من الأرضية مرفوضة ----------
do $$
declare uid uuid := '<UID_HERE>'::uuid; dev text := '<DEV_HERE>'; ok boolean := false;
begin
  begin
    insert into public.ops(op_id,user_id,device_id,hlc,ciphertext)
    values ('selftest-old', uid, dev, '0000000000001:000000:old', 'x');
  exception when others then ok := true;
  end;
  raise notice 'T3 below-floor upload rejected: %', case when ok then 'PASS' else 'FAIL' end;
end $$;

-- ---------- T4) فك الإلغاء مرفوض ----------
do $$
declare uid uuid := '<UID_HERE>'::uuid; ok boolean := false;
begin
  begin
    update public.devices set revoked = false where user_id = uid;
  exception when others then ok := true;
  end;
  raise notice 'T4 un-revoke rejected: %', case when ok then 'PASS' else 'FAIL' end;
end $$;

-- ---------- T5) إعادة تسجيل جهاز أثناء القفل مرفوضة ----------
do $$
declare uid uuid := '<UID_HERE>'::uuid; ok boolean := false;
begin
  begin
    insert into public.devices(user_id,device_id,device_name,wrapped_master_key)
    values (uid, 'dev-brand-new-test', 'x', 'x');
  exception when others then ok := true;
  end;
  raise notice 'T5 new device registration while locked rejected: %', case when ok then 'PASS' else 'FAIL' end;
end $$;

-- ---------- T6) التراجع الكامل يعيد الحالة ----------
do $$
declare uid uuid := '<UID_HERE>'::uuid; r jsonb;
begin
  r := public.ops_reset_rollback(null);
  raise notice 'T6 rollback: %', r::text;
end $$;

-- ---------- T7) Hotmail لم يتغيّر ----------
select 'T7-after' as test,
       (select count(*) from public.ops o
         where o.user_id = (select id from auth.users where email ilike '%@hotmail.com')) as hotmail_ops,
       (select md5(coalesce(string_agg(o.op_id||'|'||o.hlc||'|'||o.device_id||'|'||md5(o.ciphertext),'||' order by o.op_id),''))
          from public.ops o
         where o.user_id = (select id from auth.users where email ilike '%@hotmail.com')) as hotmail_ops_fp;
-- المتوقع: نفس القيم في T0 حرفياً ⇒ PASS

rollback;   -- لا يبقى أي أثر: لا عملية، لا إلغاء، لا أرضية
