package ma.hesabati.hesabati

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Locale
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "hesabati/updater"
        private const val BACKUP_SAF_CHANNEL = "hesabati/backup_saf"
        private const val REQ_CREATE_BACKUP_DOCUMENT = 49021
        private const val KEYSTORE_CHANNEL = "hesabati/keystore"
        private const val KEYSTORE_ALIAS = "hesabati.device.v1"
        private const val LINK_CHANNEL = "hesabati/oauth"
        private var pendingLink: String? = null
    }

    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveSourcePath: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // فتح التطبيق برابط Deep Link من البريد (استرجاع كلمة المرور):
        // الـintent الأولي لا يمرّ عبر onNewIntent، فنلتقطه هنا مرة واحدة.
        if (pendingLink == null) {
            intent?.dataString?.let { if (it.isNotEmpty()) pendingLink = it }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "getInstalledAppInfo" -> {
                            result.success(readInstalledAppInfo())
                        }
                        "verifyDownloadedApk" -> {
                            val apkPath = call.argument<String>("apkPath")
                            if (apkPath.isNullOrBlank()) {
                                result.error("INVALID_ARG", "apkPath is required", null)
                            } else {
                                result.success(verifyArchive(apkPath))
                            }
                        }
                        "canRequestPackageInstalls" -> {
                            val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                packageManager.canRequestPackageInstalls()
                            } else {
                                true
                            }
                            result.success(allowed)
                        }
                        "openUnknownSourcesSettings" -> {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                            }
                            result.success(true)
                        }
                        "launchAndroidInstaller" -> {
                            val apkPath = call.argument<String>("apkPath")
                            if (apkPath.isNullOrBlank()) {
                                result.error("INVALID_ARG", "apkPath is required", null)
                            } else {
                                result.success(launchSystemInstaller(apkPath))
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("UPDATER_NATIVE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BACKUP_SAF_CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "saveDocumentAs" -> {
                            val sourcePath = call.argument<String>("sourcePath")
                            val suggestedName = call.argument<String>("suggestedName")
                            val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                            if (sourcePath.isNullOrBlank() || suggestedName.isNullOrBlank()) {
                                result.error("INVALID_ARG", "sourcePath and suggestedName are required", null)
                            } else {
                                launchSaveDocumentPicker(
                                    sourcePath = sourcePath,
                                    suggestedName = suggestedName,
                                    mimeType = mimeType,
                                    result = result
                                )
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("BACKUP_SAF_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }


        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, KEYSTORE_CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "isAvailable" -> result.success(true)
                        "pepper" -> result.success(Base64.encodeToString(devicePepper(), Base64.NO_WRAP))
                        "seal" -> {
                            val plain = call.argument<String>("plain")
                            if (plain == null) {
                                result.error("INVALID_ARG", "plain is required", null)
                            } else {
                                result.success(sealWithKeystore(plain))
                            }
                        }
                        "open" -> {
                            val sealed = call.argument<String>("sealed")
                            if (sealed == null) {
                                result.error("INVALID_ARG", "sealed is required", null)
                            } else {
                                result.success(openWithKeystore(sealed))
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("KEYSTORE_ERROR", e.message ?: e.javaClass.simpleName, null)
                }
            }

        pendingLink = intent?.dataString
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LINK_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "consume" -> {
                        val value = pendingLink
                        pendingLink = null
                        result.success(value)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Suppress("DEPRECATION")
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.dataString
        if (data != null) pendingLink = data
    }

    private fun launchSaveDocumentPicker(
        sourcePath: String,
        suggestedName: String,
        mimeType: String,
        result: MethodChannel.Result
    ) {
        if (pendingSaveResult != null) {
            result.error("BUSY", "Another save operation is already in progress", null)
            return
        }

        val srcFile = File(sourcePath)
        if (!srcFile.exists() || !srcFile.isFile || srcFile.length() <= 0L) {
            result.error("MISSING_SOURCE", "Backup source file does not exist or is empty", null)
            return
        }

        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, suggestedName)
        }

        pendingSaveResult = result
        pendingSaveSourcePath = srcFile.absolutePath

        try {
            startActivityForResult(intent, REQ_CREATE_BACKUP_DOCUMENT)
        } catch (e: Exception) {
            pendingSaveResult = null
            pendingSaveSourcePath = null
            result.error("NO_DOCUMENT_PICKER", e.message ?: e.javaClass.simpleName, null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_CREATE_BACKUP_DOCUMENT) {
            return
        }

        val callback = pendingSaveResult
        val srcPath = pendingSaveSourcePath
        pendingSaveResult = null
        pendingSaveSourcePath = null
        if (callback == null) {
            return
        }

        val targetUri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (targetUri == null) {
            callback.success(
                mapOf(
                    "status" to "CANCELLED",
                )
            )
            return
        }

        try {
            if (srcPath.isNullOrBlank()) {
                callback.error("MISSING_SOURCE", "Source backup file path missing", null)
                return
            }
            val srcFile = File(srcPath)
            if (!srcFile.exists() || !srcFile.isFile || srcFile.length() <= 0L) {
                callback.error("MISSING_SOURCE", "Source backup file missing or empty", null)
                return
            }

            val expectedBytes = srcFile.length()
            val writtenBytes = copyFileToSafUri(srcFile, targetUri)
            if (writtenBytes != expectedBytes || writtenBytes <= 0L) {
                callback.error(
                    "INCOMPLETE_WRITE",
                    "Expected $expectedBytes bytes, wrote $writtenBytes bytes",
                    null
                )
                return
            }

            val resolvedName = resolveDisplayName(targetUri) ?: srcFile.name
            callback.success(
                mapOf(
                    "status" to "SAVED",
                    "uri" to targetUri.toString(),
                    "displayName" to resolvedName,
                    "bytesWritten" to writtenBytes,
                )
            )
        } catch (e: Exception) {
            callback.error("SAVE_FAILED", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun copyFileToSafUri(srcFile: File, targetUri: Uri): Long {
        var writtenBytes = 0L
        val pfd = try {
            contentResolver.openFileDescriptor(targetUri, "wt")
        } catch (_: Exception) {
            null
        } ?: try {
            contentResolver.openFileDescriptor(targetUri, "w")
        } catch (_: Exception) {
            null
        }

        if (pfd != null) {
            pfd.use { descriptor ->
                FileOutputStream(descriptor.fileDescriptor).use { outStream ->
                    FileInputStream(srcFile).use { inStream ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = inStream.read(buffer)
                            if (read <= 0) break
                            outStream.write(buffer, 0, read)
                            writtenBytes += read
                        }
                        outStream.flush()
                        try {
                            descriptor.fileDescriptor.sync()
                        } catch (_: Exception) {
                        }
                    }
                }
            }
            return writtenBytes
        }

        val out = contentResolver.openOutputStream(targetUri)
            ?: throw IllegalStateException("Could not open selected destination for writing")
        out.use { outStream ->
            FileInputStream(srcFile).use { inStream ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = inStream.read(buffer)
                    if (read <= 0) break
                    outStream.write(buffer, 0, read)
                    writtenBytes += read
                }
                outStream.flush()
            }
        }
        return writtenBytes
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && cursor.moveToFirst()) cursor.getString(idx) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    // ---------- Android Keystore (بلا حزم خارجية) ----------

    private fun keystoreKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getEntry(KEYSTORE_ALIAS, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(false)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun sealWithKeystore(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, keystoreKey())
        val iv = cipher.iv
        val sealed = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(iv + sealed, Base64.NO_WRAP)
    }

    private fun openWithKeystore(encoded: String): String {
        val all = Base64.decode(encoded, Base64.NO_WRAP)
        if (all.size <= 12) throw IllegalArgumentException("sealed payload too short")
        val iv = all.copyOfRange(0, 12)
        val payload = all.copyOfRange(12, all.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, keystoreKey(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(payload), Charsets.UTF_8)
    }

    /// سرّ جهازي عشوائي 32 بايت، محفوظ مشفّراً بمفتاح Keystore غير القابل للتصدير.
    private fun devicePepper(): ByteArray {
        val prefs = getSharedPreferences("hesabati_keystore", MODE_PRIVATE)
        val stored = prefs.getString("pepper", null)
        if (stored != null) {
            return Base64.decode(openWithKeystore(stored), Base64.NO_WRAP)
        }
        val fresh = ByteArray(32)
        SecureRandom().nextBytes(fresh)
        val wrapped = sealWithKeystore(Base64.encodeToString(fresh, Base64.NO_WRAP))
        prefs.edit().putString("pepper", wrapped).apply()
        return fresh
    }

    override fun onDestroy() {
        val pending = pendingSaveResult
        pendingSaveResult = null
        pendingSaveSourcePath = null
        if (pending != null) {
            try {
                pending.success(mapOf("status" to "CANCELLED"))
            } catch (_: Exception) {
            }
        }
        super.onDestroy()
    }

    private fun readInstalledAppInfo(): Map<String, Any?> {
        val pkgInfo = getInstalledPackageInfoWithCerts(packageName)
        val certMeta = extractPrimaryCertInfo(pkgInfo)
        val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
        return mapOf(
            "packageId" to packageName,
            "versionName" to (pkgInfo.versionName ?: "1.0.0"),
            "versionCode" to PackageInfoCompat.getLongVersionCode(pkgInfo).toInt(),
            "signingCertSha256" to certMeta.first,
            "isDebugSigned" to certMeta.second,
            "canInstallPackages" to canInstall,
        )
    }

    private fun verifyArchive(apkPath: String): Map<String, Any?> {
        val apkFile = File(apkPath)
        if (!apkFile.exists() || !apkFile.isFile || apkFile.length() <= 0L) {
            return mapOf("validArchive" to false, "reason" to "FILE_NOT_FOUND")
        }

        val installedInfo = getInstalledPackageInfoWithCerts(packageName)
        val (installedSha256, installedIsDebug) = extractPrimaryCertInfo(installedInfo)

        val archiveInfo = getArchivePackageInfoWithCerts(apkFile.absolutePath)
            ?: return mapOf("validArchive" to false, "reason" to "INVALID_APK_ARCHIVE")

        val (archiveSha256, archiveIsDebug) = extractPrimaryCertInfo(archiveInfo)
        val archivePkg = archiveInfo.packageName ?: ""
        val archiveVerCode = PackageInfoCompat.getLongVersionCode(archiveInfo).toInt()
        val packageMatches = archivePkg.isNotEmpty() && archivePkg == packageName
        val signatureMatches =
            installedSha256.isNotEmpty() &&
                archiveSha256.isNotEmpty() &&
                installedSha256.equals(archiveSha256, ignoreCase = true)

        return mapOf(
            "validArchive" to true,
            "packageId" to archivePkg,
            "versionName" to (archiveInfo.versionName ?: ""),
            "versionCode" to archiveVerCode,
            "signingCertSha256" to archiveSha256,
            "isDebugSigned" to archiveIsDebug,
            "installedPackageId" to packageName,
            "installedSigningCertSha256" to installedSha256,
            "installedIsDebugSigned" to installedIsDebug,
            "packageMatches" to packageMatches,
            "signatureMatches" to signatureMatches,
        )
    }

    private fun launchSystemInstaller(apkPath: String): String {
        val apkFile = File(apkPath)
        if (!apkFile.exists() || apkFile.length() <= 0L) {
            throw IllegalArgumentException("APK file not found at $apkPath")
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            return "NEED_INSTALL_PERMISSION"
        }

        val contentUri = FileProvider.getUriForFile(
            applicationContext,
            "${applicationContext.packageName}.fileprovider",
            apkFile
        )

        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        startActivity(installIntent)
        // لا نُعلن اكتمال التثبيت هنا، بل نبلّغ فقط بأن نافذة مثبّت أندرويد الرسمي قد فُتحت بانتظار موافقة المستخدم
        return "INSTALLER_LAUNCHED"
    }

    @Suppress("DEPRECATION")
    private fun getInstalledPackageInfoWithCerts(pkg: String): PackageInfo {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(
                pkg,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            packageManager.getPackageInfo(pkg, PackageManager.GET_SIGNATURES)
        }
    }

    @Suppress("DEPRECATION")
    private fun getArchivePackageInfoWithCerts(archiveFilePath: String): PackageInfo? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageArchiveInfo(
                archiveFilePath,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            packageManager.getPackageArchiveInfo(
                archiveFilePath,
                PackageManager.GET_SIGNING_CERTIFICATES
            )
        } else {
            packageManager.getPackageArchiveInfo(archiveFilePath, PackageManager.GET_SIGNATURES)
        }
    }

    @Suppress("DEPRECATION")
    private fun extractPrimaryCertInfo(pkgInfo: PackageInfo): Pair<String, Boolean> {
        val signatures: Array<Signature>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = pkgInfo.signingInfo
            if (signingInfo == null) {
                null
            } else if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            pkgInfo.signatures
        }

        val firstSig = signatures?.firstOrNull() ?: return Pair("", false)
        val rawBytes = firstSig.toByteArray()
        val digestBytes = MessageDigest.getInstance("SHA-256").digest(rawBytes)
        val sha256Hex = digestBytes.joinToString("") { "%02X".format(Locale.US, it) }

        var isDebug = false
        try {
            val certFactory = CertificateFactory.getInstance("X.509")
            val cert = certFactory.generateCertificate(ByteArrayInputStream(rawBytes)) as? X509Certificate
            val subject = cert?.subjectX500Principal?.name?.uppercase(Locale.US) ?: ""
            if (subject.contains("CN=ANDROID DEBUG")) {
                isDebug = true
            }
        } catch (_: Exception) {
            // Keep SHA-256 comparison authoritative even if subject parsing is unavailable
        }
        return Pair(sha256Hex, isDebug)
    }
}
