package dev.upcode.secure_flow_flutter_facebook

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import com.facebook.CallbackManager
import com.facebook.FacebookCallback
import com.facebook.FacebookException
import com.facebook.FacebookSdk
import com.facebook.login.LoginManager
import com.facebook.login.LoginResult
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * The native side of secure_flow_flutter_facebook on Android: classic Facebook Login on the method
 * channel `secure_flow_flutter/facebook`. It returns the access token only. The channel logic is
 * [FacebookSignIn]; this class connects it to Flutter, the activity and Meta's LoginManager.
 *
 * The SDK does not start at launch (the plugin's manifest removes its init provider and turns
 * auto-init off); the first sign-in starts it. `availability` reads the app id and the client token
 * from the manifest without starting it. One sign-in at a time per engine (one plugin instance
 * each). After a successful login the plugin logs out of the SDK, so the SDK keeps no session.
 *
 * Nothing here logs, so no token reaches logcat.
 */
class SecureFlowFlutterFacebookPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener,
    FacebookLoginDriver {
    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var activity: ActivityPluginBinding? = null
    private val callbackManager: CallbackManager = CallbackManager.Factory.create()
    private val signIn = FacebookSignIn(this)

    /**
     * Whether [callback] is registered with the SDK's LoginManager. Done on the first sign-in:
     * LoginManager.getInstance() throws while the SDK has not started.
     */
    private var callbackRegistered = false

    private val callback = object : FacebookCallback<LoginResult> {
        override fun onSuccess(result: LoginResult) = signIn.onSuccess(result.accessToken.token)

        override fun onCancel() = signIn.onCancel()

        override fun onError(error: FacebookException) =
            signIn.onError(FacebookSignInMapping.failure(error))
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "secure_flow_flutter/facebook").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (callbackRegistered) {
            LoginManager.getInstance().unregisterCallback(callbackManager)
            callbackRegistered = false
        }
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        attach(binding)

    override fun onDetachedFromActivityForConfigChanges() = detach()

    override fun onDetachedFromActivity() {
        detach()
        signIn.onActivityGone()
    }

    private fun attach(binding: ActivityPluginBinding) {
        activity = binding
        binding.addActivityResultListener(this)
    }

    private fun detach() {
        activity?.removeActivityResultListener(this)
        activity = null
    }

    /** Activity results are the SDK's only while one of this plugin's logins is on screen. */
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean =
        signIn.isLoginActive && callbackManager.onActivityResult(requestCode, resultCode, data)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) =
        signIn.handle(call.method, call.arguments, result)

    override fun isConfigured(): Boolean {
        val appContext = context ?: return false
        val metaData = try {
            appContext.packageManager
                .getApplicationInfo(appContext.packageName, PackageManager.GET_META_DATA)
                .metaData
        } catch (e: PackageManager.NameNotFoundException) {
            null
        }
        return FacebookSignInMapping.isConfigured(
            metaData?.getString(FacebookSdk.APPLICATION_ID_PROPERTY),
            metaData?.getString(FacebookSdk.CLIENT_TOKEN_PROPERTY),
        )
    }

    override fun hasActivity(): Boolean = activity?.activity != null

    override fun startSdk(): Boolean {
        val appContext = context ?: return false
        if (!FacebookSdk.isInitialized()) {
            try {
                // The only way to start the SDK once its init provider is removed; deprecated
                // because that provider normally calls it.
                @Suppress("DEPRECATION")
                FacebookSdk.sdkInitialize(appContext)
            } catch (e: Exception) {
                // FacebookException for a rejected app id or client token, or anything else.
                return false
            }
        }
        FacebookSdk.fullyInitialize()
        if (!callbackRegistered) {
            LoginManager.getInstance().registerCallback(callbackManager, callback)
            callbackRegistered = true
        }
        return FacebookSdk.isInitialized()
    }

    override fun logIn(permissions: List<String>) {
        val current = activity?.activity ?: throw IllegalStateException("No activity.")
        // Classic login: the result comes back through onActivityResult and the callback.
        LoginManager.getInstance().logIn(current, permissions)
    }

    override fun logOut() {
        LoginManager.getInstance().logOut()
    }
}
