# Hesabati — App Links

هذا المستودع يخدم ملف التحقق من روابط Android:

- `/.well-known/assetlinks.json` — يربط الحزمة `ma.hesabati.preview` ببصمة شهادة توقيع APK.
- `/auth-callback/` — صفحة تسليمٍ احتياطية: إن لم يفتح المتصفح التطبيق تلقائياً، تظهر صفحة عربية بزر «افتح Hesabati».
- `.nojekyll` — ضروري كي يُخدَم مجلد `.well-known` كما هو.

## المحتوى

```json
[
  {
    "relation": ["delegate_permission/common.handle_all_urls"],
    "target": {
      "namespace": "android_app",
      "package_name": "ma.hesabati.preview",
      "sha256_cert_fingerprints": [
        "89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51"
      ]
    }
  }
]
```

لا تُعدّل البصمة إلا إذا تغيّر مفتاح التوقيع (وهو مفتاح معاينة دائم هنا).
