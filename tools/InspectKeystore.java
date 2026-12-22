import java.io.ByteArrayInputStream;
import java.io.Console;
import java.io.FileInputStream;
import java.io.InputStream;
import java.security.Key;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.LinkedHashMap;

/**
 * فحص مفتاح التوقيع بلا كشف أي سر: يطبع بيانات عامة فقط (نوع المخزن، الأسماء
 * المستعارة، الاسم المميّز للشهادة، بصمة SHA-256، الصلاحية).
 *
 * الاستخدام المحلي (Termux، بلا حاسوب):
 *   KEYSTORE_FILE=$HOME/hesabati-release.jks java tools/InspectKeystore.java
 *   أو KEYSTORE_BASE64="$(base64 -w0 hesabati-release.jks)" java tools/InspectKeystore.java
 *   (إن لم تُمرّر KEYSTORE_PASSWORD يسأل عن كلمة المرور بلا إظهارها)
 *
 * الاستخدام في CI (تشخيص بلا طباعة أي قيمة سرية):
 *   java tools/InspectKeystore.java --diag
 *   يقرأ أزواج الأسرار من البيئة ويطبع سطراً واحداً مُجمّعاً في تعليق واحد
 *   (تعليقات GitHub محدودة العدد، فلا فائدة من سطر لكل معلومة).
 *
 * لا يكتب أي ملف، ولا يطبع أي كلمة مرور، ولا يُخرج المفتاح الخاص.
 */
public final class InspectKeystore {

    private static final List<String> LOG = new ArrayList<>();

    private static void add(String key, String value) {
        LOG.add(key + "=" + value);
    }

    private static void emit(String title) {
        System.out.println("::notice title=" + title + "::" + String.join("; ", LOG));
    }

    /** يحاول فتح المخزن بأنواع متعددة وبصيغ كلمة مرور متعددة. */
    private static KeyStore open(byte[] bytes, String rawPassword) {
        Map<String, char[]> variants = new LinkedHashMap<>();
        variants.put("exact", rawPassword.toCharArray());
        variants.put("trim-end", rawPassword.replaceAll("\\s+$", "").toCharArray());
        variants.put("strip-all", rawPassword.replaceAll("\\s+", "").toCharArray());

        for (Map.Entry<String, char[]> entry : variants.entrySet()) {
            for (String type : new String[] {"PKCS12", "JKS"}) {
                try (ByteArrayInputStream in = new ByteArrayInputStream(bytes)) {
                    KeyStore probe = KeyStore.getInstance(type);
                    probe.load(in, entry.getValue());
                    add("store-opened-with", entry.getKey());
                    add("store-type", type);
                    return probe;
                } catch (Exception ignored) {
                    // نوع أو كلمة مرور مختلفة: نجرّب التالي
                }
            }
        }
        try (ByteArrayInputStream in = new ByteArrayInputStream(bytes)) {
            KeyStore probe = KeyStore.getInstance("PKCS12");
            probe.load(in, null);
            add("store-opened-with", "empty");
            add("store-type", "PKCS12");
            return probe;
        } catch (Exception ignored) {
            return null;
        }
    }

    private static String describeMagic(byte[] b) {
        if (b.length > 4 && (b[0] & 0xFF) == 0xFE && (b[1] & 0xFF) == 0xED
                && (b[2] & 0xFF) == 0xFE && (b[3] & 0xFF) == 0xED) {
            return "jks";
        }
        if (b.length > 2 && (b[0] & 0xFF) == 0x30 && (b[1] & 0xFF) == 0x82) {
            return "pkcs12-der";
        }
        if (b.length > 2 && (b[0] & 0xFF) == 0x30) {
            return "der-other";
        }
        return "unknown";
    }

    private static byte[] decode(String raw) {
        String compact = raw.replaceAll("\\s+", "");
        try {
            add("base64", "strict");
            return Base64.getDecoder().decode(compact);
        } catch (IllegalArgumentException e) {
            add("base64", "lenient");
            return Base64.getMimeDecoder().decode(raw);
        }
    }

    private static String env(String name) {
        String value = System.getenv(name);
        return value == null ? "" : value;
    }

    /** يجرّب كل كلمات المرور المعروفة على المفتاح الخاص (بأسماء فقط). */
    private static String unlockKey(KeyStore ks, String alias, Map<String, String> candidates) {
        for (Map.Entry<String, String> entry : candidates.entrySet()) {
            if (entry.getValue() == null || entry.getValue().isEmpty()) {
                continue;
            }
            try {
                Key key = ks.getKey(alias, entry.getValue().toCharArray());
                if (key instanceof PrivateKey) {
                    return entry.getKey();
                }
            } catch (Exception ignored) {
                // ليست هي
            }
        }
        return "locked";
    }

    /** يطبع بيانات الشهادة العامة لكل مُدخل مفتاح داخل المخزن. */
    private static void inspectEntries(KeyStore ks, Map<String, String> passwordCandidates,
            String expectedAlias) {
        try {
            List<String> aliases = new ArrayList<>(Collections.list(ks.aliases()));
            add("aliases", aliases.isEmpty() ? "(none)" : String.join("|", aliases));
            if (expectedAlias != null && !expectedAlias.isBlank()) {
                add("expected-alias-present", aliases.contains(expectedAlias) ? "yes" : "no");
            }
            for (String alias : aliases) {
                if (!ks.isKeyEntry(alias)) {
                    add("entry-" + alias, "certificate-only");
                    continue;
                }
                add("key-" + alias + "-unlocked-with", unlockKey(ks, alias, passwordCandidates));
                Certificate cert = ks.getCertificate(alias);
                if (!(cert instanceof X509Certificate x509)) {
                    continue;
                }
                byte[] digest = MessageDigest.getInstance("SHA-256").digest(x509.getEncoded());
                String hex = HexFormat.of().withUpperCase().formatHex(digest);
                String colon = HexFormat.ofDelimiter(":").withUpperCase().formatHex(digest);
                String subject = x509.getSubjectX500Principal().getName();
                add("cert-" + alias + "-sha256", colon);
                add("cert-" + alias + "-subject", subject);
                add("cert-" + alias + "-validity",
                        x509.getNotBefore().toInstant() + ".." + x509.getNotAfter().toInstant());
                String keyInfo = x509.getPublicKey().getAlgorithm();
                if (x509.getPublicKey() instanceof java.security.interfaces.RSAPublicKey rsa) {
                    keyInfo = keyInfo + "-" + rsa.getModulus().bitLength();
                }
                add("cert-" + alias + "-key", keyInfo);
                if (subject.toUpperCase(Locale.ROOT).contains("CN=ANDROID DEBUG")) {
                    add("cert-" + alias + "-debug", "yes");
                }
                String expected = env("EXPECTED_CERT_SHA256");
                if (!expected.isBlank()) {
                    String clean = expected.replaceAll("[^0-9A-Fa-f]", "").toUpperCase(Locale.ROOT);
                    add("cert-" + alias + "-matches-expected", clean.equals(hex) ? "yes" : "no");
                }
            }
        } catch (Exception e) {
            add("inspection", "failed-" + e.getClass().getSimpleName());
        }
    }

    private static int diagnostic() {
        // (التسمية، سرّ المخزن، سرّ كلمة المرور، مؤشر سرّ كلمة المفتاح، مؤشر سرّ الاسم المستعار)
        String[][] pairs = {
            {"official", "KEYSTORE_BASE64", "KEYSTORE_PASSWORD", "KEY_PASSWORD", "KEY_ALIAS"},
            {"preview", "PREVIEW_KEYSTORE_BASE64", "PREVIEW_KEYSTORE_PASSWORD",
                "PREVIEW_KEY_PASSWORD", "PREVIEW_KEY_ALIAS"},
        };

        Map<String, String> passwordCandidates = new LinkedHashMap<>();
        passwordCandidates.put("KEYSTORE_PASSWORD", env("KEYSTORE_PASSWORD"));
        passwordCandidates.put("KEY_PASSWORD", env("KEY_PASSWORD"));
        passwordCandidates.put("PREVIEW_KEYSTORE_PASSWORD", env("PREVIEW_KEYSTORE_PASSWORD"));
        passwordCandidates.put("PREVIEW_KEY_PASSWORD", env("PREVIEW_KEY_PASSWORD"));

        boolean anyOpened = false;
        for (String[] pair : pairs) {
            String label = pair[0];
            String b64 = env(pair[1]);
            String password = env(pair[2]);
            String alias = env(pair[4]);
            if (b64.isBlank() || password.isBlank()) {
                add(label, "absent-secret");
                continue;
            }
            byte[] bytes;
            try {
                bytes = decode(b64);
            } catch (IllegalArgumentException e) {
                add(label, "not-base64");
                continue;
            }
            add(label + "-bytes", String.valueOf(bytes.length));
            add(label + "-magic", describeMagic(bytes));
            KeyStore ks = open(bytes, password);
            if (ks == null) {
                add(label, "cannot-open");
                continue;
            }
            anyOpened = true;
            inspectEntries(ks, passwordCandidates, alias);
        }

        emit("KEYSTORE_DIAG");
        if (!anyOpened) {
            System.out.println("::error title=KEYSTORE_STATUS::cannot-open-with-known-secrets");
            return 1;
        }
        System.out.println("::notice title=KEYSTORE_STATUS::opened");
        return 0;
    }

    private static int single() {
        byte[] bytes;
        String b64 = env("KEYSTORE_BASE64");
        String path = env("KEYSTORE_FILE");
        try {
            if (!path.isBlank()) {
                try (InputStream in = new FileInputStream(path)) {
                    bytes = in.readAllBytes();
                }
            } else if (!b64.isBlank()) {
                bytes = decode(b64);
            } else {
                add("status", "no-keystore-given");
                emit("KEYSTORE_DIAG");
                return 1;
            }
        } catch (Exception e) {
            add("status", "cannot-read-keystore");
            emit("KEYSTORE_DIAG");
            return 1;
        }

        add("bytes", String.valueOf(bytes.length));
        add("magic", describeMagic(bytes));

        String password = env("KEYSTORE_PASSWORD");
        if (password.isEmpty()) {
            Console console = System.console();
            if (console == null) {
                add("status", "password-required-set-KEYSTORE_PASSWORD");
                emit("KEYSTORE_DIAG");
                return 1;
            }
            password = new String(console.readPassword("كلمة مرور المخزن: "));
        }
        Map<String, String> candidates = new LinkedHashMap<>();
        candidates.put("KEYSTORE_PASSWORD", password);
        candidates.put("KEY_PASSWORD", env("KEY_PASSWORD"));
        KeyStore ks = open(bytes, password);
        if (ks == null) {
            add("status", "cannot-open-with-given-password");
            emit("KEYSTORE_DIAG");
            return 1;
        }
        inspectEntries(ks, candidates, env("KEY_ALIAS"));
        add("status", "opened");
        emit("KEYSTORE_DIAG");
        return 0;
    }

    public static void main(String[] args) {
        int code = (args.length > 0 && args[0].equals("--diag")) ? diagnostic() : single();
        System.exit(code);
    }
}
