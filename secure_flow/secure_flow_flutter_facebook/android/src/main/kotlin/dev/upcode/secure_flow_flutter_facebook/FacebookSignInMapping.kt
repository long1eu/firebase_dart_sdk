package dev.upcode.secure_flow_flutter_facebook

import com.facebook.FacebookException
import com.facebook.FacebookOperationCanceledException
import com.facebook.FacebookServiceException

/**
 * A failure of a Facebook Login request, as the Dart side reads it: a code from a fixed list and,
 * for an error of the Graph API, its numeric code. Never a message of the SDK or a token.
 */
data class FacebookSignInFailure(val code: String, val nativeCode: Int? = null)

/** The pure mappings of the Facebook presenter on Android. */
object FacebookSignInMapping {
    private val permission = Regex("^[a-z_]+$")

    /**
     * The permissions the Dart side sent, or null when one is not lowercase letters and
     * underscores. The Dart side checks them first; this is the second check.
     */
    fun permissions(value: Any?): List<String>? {
        if (value !is List<*>) {
            return null
        }
        val names = mutableListOf<String>()
        for (name in value) {
            if (name !is String || !permission.matches(name)) {
                return null
            }
            names.add(name)
        }
        return names
    }

    /**
     * Whether the manifest's app id and client token are set (`com.facebook.sdk.ApplicationId` and
     * `com.facebook.sdk.ClientToken`, as `@string` resources).
     */
    fun isConfigured(appId: String?, clientToken: String?): Boolean =
        !appId.isNullOrEmpty() && !clientToken.isNullOrEmpty()

    /**
     * The failure for an error of a login. Reads only the type and the Graph API error code: an
     * error of the SDK is `failed`, anything else `unknown`.
     */
    fun failure(error: Exception): FacebookSignInFailure = when (error) {
        is FacebookOperationCanceledException -> FacebookSignInFailure("canceled")
        is FacebookServiceException ->
            FacebookSignInFailure("failed", error.requestError.errorCode)
        is FacebookException -> FacebookSignInFailure("failed")
        else -> FacebookSignInFailure("unknown")
    }

    /** What the Dart side gets for the access token of a login, or null when it is empty. */
    fun answer(accessToken: String?): Map<String, Any>? =
        if (accessToken.isNullOrEmpty()) null else mapOf("accessToken" to accessToken)
}
