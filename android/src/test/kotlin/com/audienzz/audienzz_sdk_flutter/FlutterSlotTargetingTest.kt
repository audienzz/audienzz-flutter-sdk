package com.audienzz.audienzz_sdk_flutter

import com.audienzz.audienzz_sdk_flutter.ads.implementation.FlutterSlotTargeting
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class FlutterSlotTargetingTest {

    /** Stands in for a native ad or anchor: found by reflection, like the real setter. */
    class Owner {
        var received: Map<String, Collection<String>>? = null

        @Suppress("unused")
        fun setSlotTargeting(targeting: Map<String, Collection<String>>) {
            received = targeting
        }
    }

    @Test
    fun `read keeps strings and lists of strings`() {
        val read = FlutterSlotTargeting.read(
            mapOf("position" to "anchor_bottom", "zone" to listOf("home", 3), "bad" to 1),
        )
        assertEquals(mapOf("position" to listOf("anchor_bottom"), "zone" to listOf("home")), read)
    }

    @Test
    fun `apply hands the key-values to the owner`() {
        val owner = Owner()
        FlutterSlotTargeting.apply(owner, mapOf("position" to listOf("anchor_top")))
        assertEquals(mapOf("position" to listOf("anchor_top")), owner.received)
    }

    @Test
    fun `an empty map is skipped before the first load but sent when clearing`() {
        val owner = Owner()
        FlutterSlotTargeting.apply(owner, emptyMap())
        assertNull(owner.received)
        FlutterSlotTargeting.apply(owner, emptyMap(), clearing = true)
        assertEquals(emptyMap<String, List<String>>(), owner.received)
    }

    @Test
    fun `an owner without the setter is ignored`() {
        FlutterSlotTargeting.apply(Any(), mapOf("position" to listOf("x")), clearing = true)
    }
}
