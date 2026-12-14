package com.audienzz.audienzz_sdk_flutter.ads.implementation

import android.util.Log

/**
 * The `slotTargeting` load argument: per-ad key-values for the native ad unit's
 * `setSlotTargeting`.
 *
 * Called by reflection so the plugin builds and runs against a native SDK without per-slot
 * key-values; there it does nothing.
 */
internal object FlutterSlotTargeting {

    /** key -> list of strings from the method-channel arguments; anything else is dropped. */
    fun read(raw: Map<String, Any?>?): Map<String, List<String>> =
        raw.orEmpty().mapNotNull { (key, value) ->
            val values = when (value) {
                is String -> listOf(value)
                is List<*> -> value.filterIsInstance<String>()
                else -> emptyList()
            }
            if (values.isEmpty()) null else key to values
        }.toMap()

    /**
     * Replaces the app's slot key-values on `adUnit` (or an anchor). Before its first auction;
     * [clearing] also sends an empty map, to drop keys set before (an anchor's live update).
     */
    fun apply(adUnit: Any?, targeting: Map<String, List<String>>, clearing: Boolean = false) {
        if (adUnit == null || (targeting.isEmpty() && !clearing)) return
        val setter = adUnit.javaClass.methods.firstOrNull {
            it.name == "setSlotTargeting" && it.parameterTypes.size == 1 &&
                it.parameterTypes[0].isAssignableFrom(Map::class.java)
        } ?: return
        try {
            setter.invoke(adUnit, targeting)
        } catch (e: ReflectiveOperationException) {
            Log.w("AudienzzSdkFlutter", "slotTargeting not applied", e)
        }
    }
}
