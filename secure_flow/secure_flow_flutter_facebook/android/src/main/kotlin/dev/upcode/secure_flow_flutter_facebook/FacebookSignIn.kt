package dev.upcode.secure_flow_flutter_facebook

import io.flutter.plugin.common.MethodChannel

/** What [FacebookSignIn] needs from the Facebook SDK and the activity; the plugin wires it. */
interface FacebookLoginDriver {
    /** Whether the manifest has an app id and a client token. Must not start the SDK. */
    fun isConfigured(): Boolean

    /** Whether an activity is attached to show the login from. */
    fun hasActivity(): Boolean

    /** Starts the SDK once; false when it cannot start. */
    fun startSdk(): Boolean

    /** Starts the classic login; its outcome comes back through [FacebookSignIn]'s callbacks. */
    fun logIn(permissions: List<String>)

    /** Ends the SDK's own session: the app signs in to Firebase, not to the SDK. */
    fun logOut()
}

/**
 * The channel logic of the Android plugin, without Flutter's or Facebook's runtime: one login at a
 * time, its generation, its cancel, and its outcome. JVM tests drive it with a fake driver.
 *
 * A `cancel` answers the pending sign-in with `appCanceled` at once (the code of a cancel by the
 * app; `canceled` is the person's). The login stays active (busy)
 * until its outcome returns (Facebook's screen covers the app until then), and that late outcome
 * is dropped: a result of one login never answers another.
 */
class FacebookSignIn(private val driver: FacebookLoginDriver) {
    /** The login on Facebook's screen, or null. Kept after a cancel until its outcome returns. */
    private var login: Login? = null

    /** A login and, until it is answered, its Flutter result. */
    private class Login(val generation: Int, var result: MethodChannel.Result?)

    /** Whether a login is on Facebook's screen (activity results are the SDK's only then). */
    val isLoginActive: Boolean
        get() = login != null

    /** Answers a channel call [method] with [arguments] on [result]. */
    fun handle(method: String, arguments: Any?, result: MethodChannel.Result) {
        when (method) {
            "availability" -> result.success(
                mapOf("platform" to "android", "configured" to driver.isConfigured()),
            )
            "signIn" -> signIn(arguments, result)
            "cancel" -> {
                cancel((arguments as? Map<*, *>)?.get("generation"))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun signIn(arguments: Any?, result: MethodChannel.Result) {
        if (!driver.isConfigured()) {
            return sendError(result, FacebookSignInFailure("unavailable"))
        }
        if (login != null) {
            return sendError(result, FacebookSignInFailure("busy"))
        }
        val args = arguments as? Map<*, *>
        val generation = args?.get("generation") as? Int
        val permissions = FacebookSignInMapping.permissions(args?.get("permissions"))
        if (generation == null || permissions == null) {
            return sendError(result, FacebookSignInFailure("invalidRequest"))
        }
        if (!driver.hasActivity()) {
            return sendError(result, FacebookSignInFailure("noWindow"))
        }
        login = Login(generation, result)
        try {
            if (!driver.startSdk()) {
                return onError(FacebookSignInFailure("unavailable"))
            }
            driver.logIn(permissions)
        } catch (e: Exception) {
            // Whatever the SDK throws, the sign-in is answered exactly once and the plugin is free.
            onError(FacebookSignInMapping.failure(e))
        } catch (e: Throwable) {
            // An Error too (a missing class of the SDK, for example): answer, free, then let it go.
            onError(FacebookSignInFailure("unknown"))
            throw e
        }
    }

    private fun cancel(generation: Any?) {
        val current = login ?: return
        if (current.generation == generation) {
            current.result?.let { sendError(it, FacebookSignInFailure("appCanceled")) }
            current.result = null
        }
    }

    /** The login succeeded with [accessToken]; the SDK's session is ended once it is read. */
    fun onSuccess(accessToken: String?) {
        if (login == null) {
            return // not this plugin's login: its session is not ours to end
        }
        val answer = FacebookSignInMapping.answer(accessToken)
        driver.logOut()
        finish { pending ->
            if (answer == null) {
                sendError(pending, FacebookSignInFailure("invalidResponse"))
            } else {
                pending.success(answer)
            }
        }
    }

    /** The person closed Facebook's screen. */
    fun onCancel() = onError(FacebookSignInFailure("canceled"))

    /** The login failed with [failure]. */
    fun onError(failure: FacebookSignInFailure) = finish { sendError(it, failure) }

    /** The activity is gone for good: the login's result can no longer arrive. */
    fun onActivityGone() = onError(FacebookSignInFailure("noWindow"))

    /** Ends the active login: [answer] gets its result unless a cancel answered it already. */
    private fun finish(answer: (MethodChannel.Result) -> Unit) {
        val current = login ?: return
        login = null
        current.result?.let(answer)
        current.result = null
    }

    /** An error with a fixed message and, at most, an integer native code. */
    private fun sendError(result: MethodChannel.Result, failure: FacebookSignInFailure) {
        val details = failure.nativeCode?.let { mapOf("nativeCode" to it) }
        result.error(failure.code, "Facebook Login failed.", details)
    }
}
