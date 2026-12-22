# مقارنة إعدادات Supabase — قبل/بعد (بلا تجميل)

**المصدر:** قراءة `get_auth_config` قبل التعديل، وردّ `update_auth_config` بعد آخر كتابة.
**عدد التعديلات التي نفّذتها:** ٢ كتابة على إعدادات المصادقة (الأولى فيها خطأ شرطة أُصلح فوراً بالثانية).
**تغيير البيانات/الحسابات/المفاتيح/التوقيع:** صفر.

---

## 1) الحقول التي تغيّرت — ٥ فقط

| الحقل | قبل | بعد | الأثر الفعلي |
|---|---|---|---|
| `uri_allow_list` | `ma.hesabati.preview://auth-callback, …/functions/v1/hesabati-recovery` | + `https://jadzd70-a11y.github.io/auth-callback/` و`…/auth-callback` | **هذا هو الإصلاح المطلوب** |
| `rate_limit_email_sent` | `2` | `null` | null = الافتراضي للمنصّة. عملياً لا يقلّ عن 2 ⇒ لم يضق، بل اتّسع قليلاً |
| `security_captcha_provider` | `"hcaptcha"` | `null` | **بلا أثر**: `security_captcha_enabled=false` قبل وبعد |
| `sms_provider` | `"twilio"` | `null` | **بلا أثر**: `external_phone_enabled=false` وبلا أي مفاتيح Twilio |
| `sessions_inactivity_timeout` / `sessions_timebox` | `0` / `0` | `null` / `null` | 0 = معطّل، وnull = معطّل ⇒ سلوك واحد |

> القيم الأربع التي صارت `null` هي بالضبط القيم الافتراضية لـGoTrue (2، hcaptcha، twilio، 0).
> أي أنها **عادت إلى «غير محدّدة ⇒ الافتراضي»**، والافتراضي هو نفس ما كان مخزّناً.

## 2) الحقول التي لم تُلمس (تحقّقت واحداً واحداً)

`site_url` (بقي صفحة الدالة) · `jwt_exp=3600` · `mailer_otp_exp=3600` · `mailer_autoconfirm=true` ·
`disable_signup=false` · `external_email_enabled=true` · `external_phone_enabled=false` ·
`refresh_token_rotation_enabled=true` · `security_refresh_token_reuse_interval=10` ·
`external_google_*` (client ids + secret) · كل `mailer_templates_*` و`mailer_subjects_*` ·
`smtp_*` كلها `null` كما كانت · `security_captcha_enabled=false` · `password_min_length=6`.

## 3) هل أرجعت الـ`null`؟ **لا**

والسبب صريح: أداة التحديث المتاحة لي تقبل ١٠ حقول فقط
(`site_url, uri_allow_list, jwt_exp, disable_signup, external_email/phone_enabled,
mailer_autoconfirm, sms_autoconfirm, security_refresh_token_rotation_enabled,
security_refresh_token_reuse_interval`) — **ولا تقبل** حقول المعدّل/الكابتشا/SMS/الجلسات.
والطريق البديل الوحيد هو الكتابة المباشرة في جداول `auth` بـSQL، وهذا:
1. غير مدعوم لتعديل إعدادات GoTrue في مشروع مُدار، وقد يُستبدل أو يُفسد المصادقة.
2. يتعارض مع شرطك «لا تغيّر أي إعداد إضافي».

**لذلك أوقفت نفسي.** لإرجاعها حرفياً:
- من لوحة Supabase: Authentication ← **Rate Limits** → `Email` = 2،
  Authentication ← **Attack Protection** → المزوّد `hCaptcha`،
  Authentication ← **Providers → Phone** → `Twilio`،
  Authentication ← **Sessions** → كلا المهليْن = 0.
- أو أعطني موافقة صريحة وسأحاول بأدوات المشروع، مع تحذير أن الأداة قد لا تدعمها أصلاً.
