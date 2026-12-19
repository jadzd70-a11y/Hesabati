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
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * فحص مفتاح التوقيع بلا كشف أي سر: يطبع فقط بيانات عامة (نوع المخزن، الأسماء
 * المستعارة، الاسم المميّز للشهادة، بصمة SHA-256، الصلاحية).
 *
 * الاستخدام المحلي (Termux، بلا حاسوب):
 *   KEYSTORE_FILE=$HOME/hesabati-release.jks java tools/InspectKeystore.java
 *   (يسأل عن كلمة المرور بلا إظهارها على الشاشة)
 *
 * الاستخدام في CI (تشخيص وجود/صلاحية الأسرار بلا طباعة قيم):
 *   java tools/InspectKeystore.java --diag
 *   يقرأ KEYSTORE_BASE64 / KEYSTORE_PASSWORD / PREVIEW_KEYSTORE_BASE64 /
 *   PREVIEW_KEYSTORE_PASSWORD من البيئة ويطبع ناتج المحاولات كأسماء فقط.
 *
 * لا يكتب أي ملف، ولا يطبع أي كلمة مرور، ولا يُخرج المفتاح الخاص.
 */
public final class InspectKeystore {

    private static void note(String title, String value) {
        System.out.println("::notice title=" + title + "::" + value);
    }

    private static void fail(String title, String value) {
        System.out.println("::error title=" + title + "::" + value);
    }

    /** يحاول فتح المخزن بأنواع متعددة وبصيغ كلمة مرور متعددة. */
    private static KeyStore open(byte[] bytes, String rawPassword) {
        Map<String, char[]> variants = new LinkedHashMap<>();
        variants.put("exact", rawPassword.toCharArray());
        variants.put("trailing-whitespace-removed",
                rawPassword.replaceAll("\\s+$", "").toCharArray());
        variants.put("all-whitespace-removed",
                rawPassword.replaceAll("\\s+", "").toCharArray());

        for (Map.Entry<String, char[]> entry : variants.entrySet()) {
            for (String type : new String[] {"PKCS12", "JKS"}) {
                try (ByteArrayInputStream in = new ByteArrayInputStream(bytes)) {
                    KeyStore probe = KeyStore.getInstance(type);
                    probe.load(in, entry.getValue());
                    note("OPENED_PASSWORD_VARIANT", entry.getKey());
                    note("OPENED_KEYSTORE_TYPE", type);
                    return probe;
                } catch (Exception ignored) {
                    // نوع أو كلمة مرور مختلفة: نجرّب التالي
                }
            }
        }
        // مخزن PKCS12 بلا كلمة مرور إطلاقاً (نادر لكنه موجود)
        try (ByteArrayInputStream in = new ByteArrayInputStream(bytes)) {
            KeyStore probe = KeyStore.getInstance("PKCS12");
            probe.load(in, null);
            note("OPENED_PASSWORD_VARIANT", "empty");
            note("OPENED_KEYSTORE_TYPE", "PKCS12");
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
            note("KEYSTORE_BASE64_FORMAT", "strict");
            return Base64.getDecoder().decode(compact);
        } catch (IllegalArgumentException e) {
            note("KEYSTORE_BASE64_FORMAT", "lenient");
            return Base64.getMimeDecoder().decode(raw);
        }
    }

    /** يطبع بيانات الشهادة العامة لكل مُدخل مفتاح داخل المخزن. */
    private static void inspectEntries(KeyStore ks, String keyPassword, String expectedAlias) {
        try {
            List<String> aliases = new ArrayList<>(Collections.list(ks.aliases()));
            note("ALIASES", aliases.isEmpty() ? "(لا شيء)" : String.join("|", aliases));
            if (expectedAlias != null && !expectedAlias.isBlank()) {
                note("EXPECTED_ALIAS_PRESENT", aliases.contains(expectedAlias) ? "yes" : "no");
            }
            for (String alias : aliases) {
                if (!ks.isKeyEntry(alias)) {
                    note("ENTRY_" + alias, "certificate-only");
                    continue;
                }
                Key key = null;
                try {
                    key = ks.getKey(alias, keyPassword.toCharArray());
                } catch (Exception e) {
                    // كلمة مرور المفتاح مختلفة عن كلمة مرور المخزن
                }
                note("ENTRY_" + alias + "_KEY_UNLOCKED", key instanceof PrivateKey ? "yes" : "no");
                Certificate cert = ks.getCertificate(alias);
                if (!(cert instanceof X509Certificate x509)) {
                    continue;
                }
                byte[] digest = MessageDigest.getInstance("SHA-256").digest(x509.getEncoded());
                String hex = HexFormat.of().withUpperCase().formatHex(digest);
                String colon = HexFormat.ofDelimiter(":").withUpperCase().formatHex(digest);
                String subject = x509.getSubjectX500Principal().getName();
                note("CERT_" + alias + "_SHA256", colon);
                note("CERT_" + alias + "_SUBJECT", subject);
                note("CERT_" + alias + "_VALIDITY",
                        x509.getNotBefore().toInstant() + ".." + x509.getNotAfter().toInstant());
                if (subject.toUpperCase(Locale.ROOT).contains("CN=ANDROID DEBUG")) {
                    note("CERT_" + alias + "_DEBUG", "yes");
                }
                String expected = System.getenv("EXPECTED_CERT_SHA256");
                if (expected != null && !expected.isBlank()) {
                    String clean = expected.replaceAll("[^0-9A-Fa-f]", "").toUpperCase(Locale.ROOT);
                    note("CERT_" + alias + "_MATCHES_EXPECTED", clean.equals(hex) ? "yes" : "no");
                }
            }
        } catch (Exception e) {
            fail("KEYSTORE_INSPECTION", "failed-" + e.getClass().getSimpleName());
        }
    }

    private static String env(String name) {
        String value = System.getenv(name);
        return value == null ? "" : value;
    }

    private static int diagnostic() {
        String[][] candidates = {
            {"official", "KEYSTORE_BASE64", "KEYSTORE_PASSWORD", "KEY_PASSWORD", "KEY_ALIAS"},
            {"preview", "PREVIEW_KEYSTORE_BASE64", "PREVIEW_KEYSTORE_PASSWORD",
                "PREVIEW_KEY_PASSWORD", "PREVIEW_KEY_ALIAS"},
            {"official-with-preview-password", "KEYSTORE_BASE64", "PREVIEW_KEYSTORE_PASSWORD",
                "PREVIEW_KEY_PASSWORD", "KEY_ALIAS"},
            {"preview-with-official-password", "PREVIEW_KEYSTORE_BASE64", "KEYSTORE_PASSWORD",
                "KEY_PASSWORD", "PREVIEW_KEY_ALIAS"},
        };

        boolean anyOpened = false;
        for (String[] candidate : candidates) {
            String label = candidate[0];
            String b64 = env(candidate[1]);
            String password = env(candidate[2]);
            String keyPassword = env(candidate[3]);
            String alias = env(candidate[4]);
            if (b64.isBlank() || password.isBlank()) {
                note("TRY_" + label, "skipped");
                continue;
            }
            byte[] bytes;
            try {
                bytes = decode(b64);
            } catch (IllegalArgumentException e) {
                note("TRY_" + label, "not-base64");
                continue;
            }
            note("TRY_" + label + "_BYTES", String.valueOf(bytes.length));
            note("TRY_" + label + "_MAGIC", describeMagic(bytes));
            KeyStore ks = open(bytes, password);
            if (ks == null) {
                note("TRY_" + label, "cannot-open");
                continue;
            }
            anyOpened = true;
            note("TRY_" + label, "opened");
            inspectEntries(ks, keyPassword, alias);
        }

        if (!anyOpened) {
            fail("KEYSTORE_STATUS", "cannot-open-with-any-known-secret-pair");
            return 1;
        }
        note("KEYSTORE_STATUS", "opened");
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
                fail("KEYSTORE_STATUS", "no-keystore-given");
                return 1;
            }
        } catch (Exception e) {
            fail("KEYSTORE_STATUS", "cannot-read-keystore");
            return 1;
        }

        note("KEYSTORE_BYTES", String.valueOf(bytes.length));
        note("KEYSTORE_MAGIC", describeMagic(bytes));

        String password = env("KEYSTORE_PASSWORD");
        if (password.isEmpty()) {
            Console console = System.console();
            if (console == null) {
                fail("KEYSTORE_STATUS", "password-required-set-KEYSTORE_PASSWORD");
                return 1;
            }
            password = new String(console.readPassword("كلمة مرور المخزن: "));
        }
        KeyStore ks = open(bytes, password);
        if (ks == null) {
            fail("KEYSTORE_STATUS", "cannot-open-with-given-password");
            return 1;
        }
        inspectEntries(ks, password, env("KEY_ALIAS"));
        note("KEYSTORE_STATUS", "opened");
        return 0;
    }

    public static void main(String[] args) {
        int code = (args.length > 0 && args[0].equals("--diag")) ? diagnostic() : single();
        System.exit(code);
    }
}
