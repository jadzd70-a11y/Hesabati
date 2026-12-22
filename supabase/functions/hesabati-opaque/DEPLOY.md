# نشر دالة `hesabati-opaque` — خطوات دقيقة

> **لم يُنفَّذ أي نشر.** هذه التعليمات جاهزة للتنفيذ بعد موافقتك النهائية فقط.

## الهدف

| العنصر | القيمة |
|---|---|
| المشروع | `ivdkenslvyvlzkggvpjq` — **Hesabati-Cloud** (eu-central-1) |
| الدالة | `hesabati-opaque` |
| الدوال المنشورة حالياً | **لا شيء** (تم التحقق من القائمة) |
| `verify_jwt` | `false` (مقصود ومبرَّر أدناه) |

## 1) توليد السرّين (مرة واحدة، على جهازك)

```bash
head -c 32 /dev/urandom | base64 > setup.b64     # OPAQUE_SETUP_B64
head -c 32 /dev/urandom | base64 > pepper.b64    # OPAQUE_BUCKET_PEPPER
```

- **لا تُدخل هذين الملفين إلى Git ولا إلى أي APK ولا إلى السجلات.**
- `OPAQUE_SETUP_B64` هو هوية الخادم السرّية: **تغييره يُبطل كل الحسابات المسجّلة**.
- احفظ نسخة احتياطية منه في مدير أسرار؛ فقدانه = فقدان القدرة على الدخول لكل المستخدمين.

## 2) ضبط الأسرار على المشروع

```bash
supabase secrets set \
  OPAQUE_SETUP_B64="$(cat setup.b64)" \
  OPAQUE_BUCKET_PEPPER="$(cat pepper.b64)" \
  --project-ref ivdkenslvyvlzkggvpjq
```

`DATABASE_URL` يوفّره Supabase Edge تلقائياً — لا تضبطه يدوياً.

## 3) الجداول (خطوة منفصلة تحتاج موافقة صريحة)

```bash
psql "$SUPABASE_DB_URL" -f supabase/functions/hesabati-opaque/schema.sql
```

تنشئ **جداول مستقلة**: `hesabati_opaque_verifiers` · `hesabati_opaque_flows` ·
`hesabati_opaque_attempts` · `hesabati_opaque_gc()`، مع:

- `enable row level security` على الثلاثة،
- `revoke all … from anon, authenticated`،
- **بلا أي سياسة** ⇒ لا وصول مباشر عبر PostgREST، الدالة وحدها تصل.

لا تحذف ولا تعدّل ولا تلمس أي جدول قائم (`opaque_flows` · `credential_verifiers` ·
`auth_attempts` تبقى كما هي تماماً).

## 4) بناء نواة WASM ووضعها مكانها (مثبَّت بالكامل)

```bash
rustup toolchain install 1.85 --profile minimal
rustup target add wasm32-unknown-unknown --toolchain 1.85

cd poc/opaque-wasm
cargo +1.85 generate-lockfile     # Cargo.lock يجب أن يكون مُودَعاً في Git
cargo +1.85 build --release --locked --target wasm32-unknown-unknown
cp target/wasm32-unknown-unknown/release/opaque_wasm.wasm \
   ../../supabase/functions/hesabati-opaque/opaque_core.wasm
sha256sum ../../supabase/functions/hesabati-opaque/opaque_core.wasm
```

> قارن البصمة الناتجة ببصمة التشغيل الأخضر لـ `opaque-edge-integration`
> (تُنشر في تعليق الكوميت). **إن اختلفت، لا تنشر.**

> البناء يتطلب `--locked`: أي تغيّر في شجرة التبعيات يوقف البناء بدل أن يُنتج
> وحدة مختلفة بصمت. لا تُرقِّ `opaque-ke` أبداً بعد أول تسجيل — الترقية تغيّر
> اشتقاق `ServerSetup` وتبطل كل الحسابات.

## 4.5) سرّ التشخيص المؤقت (`/selftest`)

`GET /selftest` **لا يعمل إلا** إذا ضُبط `OPAQUE_DIAGNOSTIC_TOKEN` (≥ 32 حرفاً) في
أسرار الدالة، وأُرسلت ترويسة `x-diag-token` مطابقة تماماً. بدون السرّ يُعاد
**404** كأن المسار غير موجود، فلا يكشف شيئاً.

```bash
# قبل النشر: توليد وضبط
DIAG=$(openssl rand -hex 32)
supabase secrets set OPAQUE_DIAGNOSTIC_TOKEN="$DIAG" --project-ref ivdkenslvyvlzkggvpjq

# بعد النشر: الفحص (لا تطبع السرّ في أي ملف أو سجل)
FN=https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-opaque
curl -s -H "x-diag-token: $DIAG" "$FN/selftest" | python3 -m json.tool

# بعد انتهاء التشخيص: تعطيله نهائياً
supabase secrets unset OPAQUE_DIAGNOSTIC_TOKEN --project-ref ivdkenslvyvlzkggvpjq
unset DIAG
```

بعد `unset` تُعاد الدالة للنشر تلقائياً ويعود `/selftest` إلى **404**.
**لا يتأثر** `/health` ولا `/register/*` ولا `/login/*` إطلاقاً.

> السرّ لا يُسجَّل ولا يُعاد في الاستجابة (لا في النجاح ولا في الفشل)، والمقارنة
> ثابتة الزمن. أعد تدويره في أي وقت: `secrets set` جديد ثم تحديث متغيّرك المحلي.

## 5) النشر

```bash
supabase functions deploy hesabati-opaque \
  --project-ref ivdkenslvyvlzkggvpjq \
  --no-verify-jwt
```

## 6) التحقق بعد النشر

```bash
curl -s https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-opaque/health
# {"ok":true,"version":"2027.1","ttl_ms":90000,"durable":true}

curl -s -X POST .../login/start -d '{"user":"x","ke1":[1]}' -H 'content-type: application/json'
# {"error":"invalid_request"}  (401 — لا يكشف وجود الحساب)
```

ثم: تسجيل حساب تجريبي واحد من التطبيق، ثم دخول من تثبيت ثانٍ.

## لماذا `verify_jwt: false` آمن هنا

| الحماية | التفصيل |
|---|---|
| لا مسار يقرأ بيانات | كل المسارات بروتوكولية: `ke1/ke2/ke3/upload` فقط |
| حدّان للمعدّل | 8 محاولات/حساب و24/IP كل 10 دقائق — دائم في Postgres |
| معرّفات مبحوظة | HMAC-SHA256 بالسرّ: لا بريد ولا اسم مستخدم في القاعدة |
| أخطاء موحّدة | 400/401/409 كلها `{"error":"invalid_request"}` — لا تعداد حسابات |
| استهلاك ذرّي | `update ... where used_at is null` — التدفق يُستخدم مرة واحدة |
| لا أسرار في السجلات | لا تُطبع أجسام الطلبات؛ السرّ لا يخرج في أي استجابة |
| الخادم لا يرى المفاتيح | MK وKEK وexport_key لا تُرسل إطلاقاً |

## التراجع (Rollback)

```bash
supabase functions delete hesabati-opaque --project-ref ivdkenslvyvlzkggvpjq
```
حذف الدالة لا يمسّ بيانات المستخدمين المحلية ولا جداول المالية.
