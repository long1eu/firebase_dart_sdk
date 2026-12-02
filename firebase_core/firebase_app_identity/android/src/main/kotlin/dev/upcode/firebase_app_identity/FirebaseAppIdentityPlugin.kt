package dev.upcode.firebase_app_identity

import android.content.Context
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Answers `read` on the channel `firebase_app_identity` with the app's package name and the SHA-1
 * of the certificate that signed it, as the native Firebase SDKs send them. The SHA-1 is null when
 * the app has more than one signer.
 */
class FirebaseAppIdentityPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "firebase_app_identity")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "read") return result.notImplemented()
        result.success(
            mapOf(
                "androidPackageName" to context.packageName,
                "androidCertSha1" to certSha1(),
            ),
        )
    }

    private fun certSha1(): String? {
        val pm = context.packageManager
        val name = context.packageName
        val signers: Array<Signature>? =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pm.getPackageInfo(name, PackageManager.GET_SIGNING_CERTIFICATES)
                    .signingInfo?.apkContentsSigners
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(name, PackageManager.GET_SIGNATURES).signatures
            }
        val signer = signers?.singleOrNull() ?: return null
        return MessageDigest.getInstance("SHA-1").digest(signer.toByteArray())
            .joinToString("") { "%02X".format(it) }
    }
}
