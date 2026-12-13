# Android App Links — ملف التحقق ونطاق نملكه

**الحالة الآن (مُقاسة فعلياً، 2026-12-13):**

| العنوان | HTTP | المحتوى | package | fingerprint |
|---|---|---|---|---|
| `https://ivdkenslvyvlzkggvpjq.supabase.co/.well-known/assetlinks.json` | **404** | `{"error":"requested path is invalid"}` | لا | لا |
| `https://jadzd70-a11y.github.io/.well-known/assetlinks.json` | **404** | صفحة 404 من GitHub | لا | لا |
| `https://jadzd70-a11y.github.io/Hesabati/.well-known/assetlinks.json` | **404** | صفحة 404 من GitHub | لا | لا |

⇒ **App Links غير موثقة**، ولا ندّعي أن الضغط على Reset password يفتح التطبيق مباشرة.
حساب GitHub المتصل لا يملك صلاحية إنشاء مستودع `jadzd70-a11y.github.io` ولا تفعيل Pages (`403`)، لذلك هذه هي الخطوة الوحيدة التي تحتاج يدك.

---

## الخيار أ — `jadzd70-a11y.github.io` (مجاني، 3 دقائق، موصى به)

1. على github.com: **New repository** ← الاسم بالضبط **`jadzd70-a11y.github.io`** ← Public ← Create.
2. ارفع هذه الملفات الأربعة إلى **جذر المستودع** (Add file → Upload files):
   - `.well-known/assetlinks.json` ← انسخ محتوى `docs/applinks/assetlinks.json`
   - `auth-callback/index.html` ← انسخ محتوى `docs/applinks/auth-callback/index.html`
   - `.nojekyll` (ملف فارغ تماماً — ضروري كي يُخدَم مجلد `.well-known`)
   - `index.html` (اختياري: صفحة بسيطة تقول «Hesabati»)
3. Settings → Pages → Source: **Deploy from a branch** · Branch: `main` · Folder: `/ (root)` → Save.
4. انتظر ~60 ثانية ثم افتح: `https://jadzd70-a11y.github.io/.well-known/assetlinks.json`
   المتوقع: `200` مع `Content-Type: application/json` ويحتوي `ma.hesabati.preview` والبصمة أدناه.

**البصمة الصحيحة** (مستخرجة من APK المنشور عبر `openssl x509 -fingerprint -sha256`):

```
89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51
```

## الخيار ب — نطاق مملوك (مثلاً `hesabati.app`)

نفس الملفات على جذر النطاق (Cloudflare Pages / Netlify / Vercel / GitHub Pages مع Custom domain). المطلوب فقط:
`https://<domain>/.well-known/assetlinks.json` بحالة 200 ونوع `application/json`.

---

## بعد نشر الملف: 3 خطوات لأفتح لك الصفر-نقرة

1. **التطبيق**: أضيف/أُفعّل intent-filter:
   ```xml
   <intent-filter android:autoVerify="true">
     <action android:name="android.intent.action.VIEW" />
     <category android:name="android.intent.category.DEFAULT" />
     <category android:name="android.intent.category.BROWSABLE" />
     <data android:scheme="https"
           android:host="jadzd70-a11y.github.io"
           android:pathPrefix="/auth-callback" />
   </intent-filter>
   ```
   (حضّرت البنية له في هذا الفرع؛ يُبنى APK جديد بعده.)
2. **Supabase**: `redirect_to = https://jadzd70-a11y.github.io/auth-callback` + إضافته إلى `uri_allow_list` (أستطيع تنفيذها عبر Connector).
3. **التحقق على الهاتف** (أنت أو أي شخص لديه adb):
   ```
   adb shell pm get-app-links ma.hesabati.preview
   adb shell pm verify-app-links --re-verify ma.hesabati.preview
   adb shell pm get-app-links ma.hesabati.preview      # المتوقع: verified
   adb shell am start -a android.intent.action.VIEW \
     -d "https://jadzd70-a11y.github.io/auth-callback#access_token=test&type=recovery"
   ```
   المتوقع: يفتح Hesabati مباشرة على شاشة «كود سري جديد» (الرمز في الاختبار أعلاه وهمي، فلا يتغيّر شيء).

**بدون هذه الخطوة**، ما يعمل حالياً هو: صفحة تسليم HTTPS + خيار «فتح في Hesabati» في المتصفح (نقرة واحدة)، وليس App Links موثقة.
