package dev.upcode.secure_flow_flutter_facebook

import com.facebook.FacebookException
import com.facebook.FacebookOperationCanceledException
import io.flutter.plugin.common.MethodChannel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** JVM tests of the Android channel logic, with a fake in place of the SDK and the activity. */
internal class FacebookSignInTest {
    /** Records what the channel logic asks of the SDK. */
    private class FakeDriver : FacebookLoginDriver {
        var configured = true
        var activity = true
        var sdkStarts = 0
        var logIns = mutableListOf<List<String>>()
        var logOuts = 0
        var throwOnLogIn: Throwable? = null
        var throwOnStart: Exception? = null
        var startResult = true

        override fun isConfigured() = configured

        override fun hasActivity() = activity

        override fun startSdk(): Boolean {
            sdkStarts++
            throwOnStart?.let { throw it }
            return startResult
        }

        override fun logIn(permissions: List<String>) {
            throwOnLogIn?.let { throw it }
            logIns.add(permissions)
        }

        override fun logOut() {
            logOuts++
        }
    }

    /** Records every answer; a second answer to one call is a bug that the tests check for. */
    private class FakeResult : MethodChannel.Result {
        val answers = mutableListOf<Any?>()

        val errorCode: String?
            get() = (answers.singleOrNull() as? Error)?.code

        data class Error(val code: String, val message: String?, val details: Any?)

        override fun success(result: Any?) {
            answers.add(result)
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            answers.add(Error(errorCode, errorMessage, errorDetails))
        }

        override fun notImplemented() {
            answers.add("notImplemented")
        }
    }

    private fun valid(generation: Int = 1): Map<String, Any> =
        mapOf("permissions" to listOf("email", "public_profile"), "generation" to generation)

    private fun call(signIn: FacebookSignIn, method: String, arguments: Any?): FakeResult =
        FakeResult().also { signIn.handle(method, arguments, it) }

    @Test
    fun availabilityReadsTheConfigurationWithoutStartingTheSdk() {
        val driver = FakeDriver()
        val signIn = FacebookSignIn(driver)
        assertEquals(
            listOf<Any?>(mapOf("platform" to "android", "configured" to true)),
            call(signIn, "availability", null).answers,
        )
        driver.configured = false
        assertEquals(
            listOf<Any?>(mapOf("platform" to "android", "configured" to false)),
            call(signIn, "availability", null).answers,
        )
        assertEquals(0, driver.sdkStarts)
    }

    /** Every refusal with all other arguments valid, so that each check is reached. */
    @Test
    fun refusalsComeBeforeAnyLoginAndDoNotStartTheSdk() {
        val cases = mutableMapOf<String, Any?>()
        for (key in listOf("generation", "permissions")) {
            cases["missing $key"] = valid() - key
        }
        cases["bad permission"] = valid() + ("permissions" to listOf("email public_profile"))
        cases["generation not an int"] = valid() + ("generation" to "1")
        cases["no arguments"] = null
        for ((name, arguments) in cases) {
            val driver = FakeDriver()
            assertEquals("invalidRequest", call(FacebookSignIn(driver), "signIn", arguments).errorCode, name)
            assertEquals(0, driver.sdkStarts, name)
            assertTrue(driver.logIns.isEmpty(), name)
        }
        val notConfigured = FakeDriver().apply { configured = false }
        assertEquals("unavailable", call(FacebookSignIn(notConfigured), "signIn", valid()).errorCode)
        val noActivity = FakeDriver().apply { activity = false }
        assertEquals("noWindow", call(FacebookSignIn(noActivity), "signIn", valid()).errorCode)
        assertEquals(0, notConfigured.sdkStarts + noActivity.sdkStarts)
    }

    @Test
    fun aSuccessfulLoginAnswersTheAccessTokenAndLogsOut() {
        val driver = FakeDriver()
        val signIn = FacebookSignIn(driver)
        val result = call(signIn, "signIn", valid())
        assertEquals(1, driver.sdkStarts)
        assertEquals(listOf(listOf("email", "public_profile")), driver.logIns)
        assertTrue(signIn.isLoginActive)
        assertTrue(result.answers.isEmpty())

        signIn.onSuccess("EAAB-token")
        assertEquals(listOf<Any?>(mapOf("accessToken" to "EAAB-token")), result.answers)
        assertEquals(1, driver.logOuts)
        assertFalse(signIn.isLoginActive)

        // A late or repeated outcome answers nothing.
        signIn.onCancel()
        assertEquals(1, result.answers.size)
    }

    @Test
    fun anEmptyTokenIsAnInvalidResponse() {
        val signIn = FacebookSignIn(FakeDriver())
        val result = call(signIn, "signIn", valid())
        signIn.onSuccess("")
        assertEquals("invalidResponse", result.errorCode)
    }

    @Test
    fun busyWhileALoginIsActive() {
        val driver = FakeDriver()
        val signIn = FacebookSignIn(driver)
        call(signIn, "signIn", valid(1))
        assertEquals("busy", call(signIn, "signIn", valid(2)).errorCode)
        assertEquals(1, driver.logIns.size)
    }

    /** A cancel answers at once but keeps the login active until its outcome returns. */
    @Test
    fun aCancelAnswersOnceAndStaysBusyUntilTheLateOutcome() {
        val driver = FakeDriver()
        val signIn = FacebookSignIn(driver)
        val first = call(signIn, "signIn", valid(7))

        assertEquals(listOf<Any?>(null), call(signIn, "cancel", mapOf("generation" to 6)).answers)
        assertTrue(first.answers.isEmpty())

        assertEquals(listOf<Any?>(null), call(signIn, "cancel", mapOf("generation" to 7)).answers)
        assertEquals("appCanceled", first.errorCode)
        assertTrue(signIn.isLoginActive)
        assertEquals("busy", call(signIn, "signIn", valid(8)).errorCode)

        // The late outcome of the cancelled login answers nothing and frees the plugin. Nobody
        // gets its token, and the SDK must not keep it either: it is logged out all the same.
        assertEquals(0, driver.logOuts)
        signIn.onSuccess("EAAB-late")
        assertEquals(1, driver.logOuts)
        assertEquals(1, first.answers.size)
        assertFalse(signIn.isLoginActive)
        val next = call(signIn, "signIn", valid(9))
        signIn.onCancel()
        assertEquals("canceled", next.errorCode)
    }

    @Test
    fun theActivityGoingAwayEndsTheLogin() {
        val signIn = FacebookSignIn(FakeDriver())
        val result = call(signIn, "signIn", valid())
        signIn.onActivityGone()
        assertEquals("noWindow", result.errorCode)
        assertFalse(signIn.isLoginActive)
        signIn.onActivityGone() // nothing pending: no answer
        assertEquals(1, result.answers.size)
    }

    /** Whatever logIn throws, the sign-in is answered exactly once and the plugin is free. */
    @Test
    fun anyExceptionFromLogInIsAnsweredOnce() {
        for ((thrown, code) in listOf<Pair<Exception, String>>(
            FacebookException() to "failed",
            FacebookOperationCanceledException() to "canceled",
            IllegalStateException("secret native text") to "unknown",
        )) {
            val driver = FakeDriver().apply { throwOnLogIn = thrown }
            val signIn = FacebookSignIn(driver)
            val result = call(signIn, "signIn", valid())
            assertEquals(code, result.errorCode, thrown.javaClass.simpleName)
            assertFalse(signIn.isLoginActive)
        }
    }

    /** An error carries a fixed message and at most an integer code: no token or native text. */
    @Test
    fun errorsCarryAFixedMessageAndOnlyAnIntegerCode() {
        val signIn = FacebookSignIn(FakeDriver())
        val result = call(signIn, "signIn", valid())
        signIn.onError(FacebookSignInFailure("failed", 190))
        val error = result.answers.single() as FakeResult.Error
        assertEquals("failed", error.code)
        assertEquals("Facebook Login failed.", error.message)
        assertEquals(mapOf("nativeCode" to 190), error.details)

        val plain = call(FacebookSignIn(FakeDriver().apply { configured = false }), "signIn", valid())
        assertNull((plain.answers.single() as FakeResult.Error).details)
    }

    /** An Error from logIn is answered, frees the plugin, and is rethrown. */
    @Test
    fun anErrorFromLogInDoesNotLeaveThePluginBusy() {
        val driver = FakeDriver().apply { throwOnLogIn = NoClassDefFoundError("com/facebook/X") }
        val signIn = FacebookSignIn(driver)
        val result = FakeResult()
        val thrown = runCatching { signIn.handle("signIn", valid(), result) }.exceptionOrNull()
        assertTrue(thrown is NoClassDefFoundError)
        assertEquals("unknown", result.errorCode)
        assertFalse(signIn.isLoginActive)
    }

    /** startSdk failing or throwing is answered once and frees the plugin. */
    @Test
    fun aFailedSdkStartIsAnsweredOnce() {
        for (driver in listOf(
            FakeDriver().apply { startResult = false },
            FakeDriver().apply { throwOnStart = IllegalStateException("no") },
        )) {
            val signIn = FacebookSignIn(driver)
            val result = call(signIn, "signIn", valid())
            assertEquals(1, result.answers.size)
            assertFalse(signIn.isLoginActive)
            assertTrue(driver.logIns.isEmpty())
        }
    }

    /** An outcome with no login of this plugin pending does not end the SDK's session. */
    @Test
    fun anOutcomeWithoutALoginDoesNotLogOut() {
        val driver = FakeDriver()
        FacebookSignIn(driver).onSuccess("EAAB-someone-else")
        assertEquals(0, driver.logOuts)
    }

    @Test
    fun anUnknownMethod() {
        assertEquals(listOf<Any?>("notImplemented"), call(FacebookSignIn(FakeDriver()), "nope", null).answers)
    }

    @Test
    fun mappings() {
        assertEquals(listOf("email", "user_birthday"), FacebookSignInMapping.permissions(listOf("email", "user_birthday")))
        assertNull(FacebookSignInMapping.permissions(listOf("email,public_profile")))
        assertNull(FacebookSignInMapping.permissions(listOf("")))
        assertNull(FacebookSignInMapping.permissions("email"))
        assertTrue(FacebookSignInMapping.isConfigured("000000000000000", "client-token"))
        assertFalse(FacebookSignInMapping.isConfigured("000000000000000", ""))
        assertFalse(FacebookSignInMapping.isConfigured(null, "client-token"))
        assertNull(FacebookSignInMapping.answer(null))
        assertEquals(mapOf<String, Any>("accessToken" to "t"), FacebookSignInMapping.answer("t"))
    }
}
