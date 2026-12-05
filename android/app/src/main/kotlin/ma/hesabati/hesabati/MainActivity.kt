package ma.hesabati.hesabati

import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Locale

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "hesabati/updater"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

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
