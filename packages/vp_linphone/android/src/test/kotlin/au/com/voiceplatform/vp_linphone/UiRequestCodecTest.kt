package au.com.voiceplatform.vp_linphone

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import org.junit.jupiter.api.Test

/**
 * The kinds of a [UiRequestMsg] on the channel to Dart, where each is a number:
 * the iPhone's two are 2 and 3 on both sides (pigeons/messages.dart). Android
 * never sends them, but its codec must know them.
 */
class UiRequestCodecTest {

    /** Live to Dart, and the answer to `takeUiRequest`. */
    private val codecs = listOf(VpLinphoneEventsApi.codec, VpLinphoneHostApi.codec)

    /** As it goes over the channel, ready to be read. */
    private fun encoded(request: UiRequestMsg): List<ByteBuffer> = codecs.map { codec ->
        val bytes = codec.encodeMessage(request)!!
        bytes.order(ByteOrder.nativeOrder())
        bytes.rewind()
        bytes
    }

    @Test
    fun everyKindKeepsItsNumber() {
        val numbers = UiRequestKindMsg.values().associate { it.name to it.raw }
        assertEquals(mapOf("SHOW_INCOMING" to 0, "SHOW_CALL" to 1, "SHOW_VOICEMAIL" to 2, "SHOW_MESSAGES" to 3), numbers)
        for (kind in UiRequestKindMsg.values()) assertEquals(kind, UiRequestKindMsg.ofRaw(kind.raw))
    }

    @Test
    fun everyKindGoesThereAndBack() {
        for (kind in UiRequestKindMsg.values()) {
            // The iPhone's two name no call.
            for (callId in listOf("call-1", "")) {
                val request = UiRequestMsg(kind, callId)
                encoded(request).forEachIndexed { i, bytes ->
                    assertEquals(kind.raw.toLong(), bytes.getLong(KIND_AT), kind.name)
                    assertEquals<Any?>(request, codecs[i].decodeMessage(bytes))
                }
            }
        }
    }

    @Test
    fun aKindNobodyKnowsIsAnErrorAndNeverAnotherKind() {
        for (unknown in listOf(4L, -1L)) {
            assertNull(UiRequestKindMsg.ofRaw(unknown.toInt()))
            encoded(UiRequestMsg(UiRequestKindMsg.SHOW_MESSAGES, "")).forEachIndexed { i, bytes ->
                bytes.putLong(KIND_AT, unknown)
                assertFailsWith<NullPointerException> { codecs[i].decodeMessage(bytes) }
            }
        }
    }

    private companion object {
        /** After the request's type, the list's type and size, the kind's type and the number's. */
        const val KIND_AT = 5
    }
}
