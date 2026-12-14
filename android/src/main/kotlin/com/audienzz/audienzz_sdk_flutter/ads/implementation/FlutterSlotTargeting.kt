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
    fun apply(
        adUnit: Any?,
        targeting: Map<String, List<String>>,
        clearing: Boolean = false,
        sdk: Map<String, List<String>> = emptyMap(),
    ) {
        if (adUnit == null || (targeting.isEmpty() && sdk.isEmpty() && !clearing)) return
        val setter = mapSetter(adUnit, "setSlotTargeting") ?: return
        // The SDK's own key-values (`au_bp`, `au_sm`): a native SDK that owns these keys drops them
        // from the app's layer, so they go to its SDK layer; an older one gets them with the app's.
        val sdkSetter = if (sdk.isEmpty()) null else mapSetter(adUnit, "setSdkSlotTargeting")
        try {
            if (sdk.isEmpty() || sdkSetter != null) {
                setter.invoke(adUnit, targeting)
                sdkSetter?.invoke(adUnit, sdk.mapNotNull { (k, v) -> v.firstOrNull()?.let { k to it } }.toMap())
            } else {
                setter.invoke(adUnit, targeting + sdk)
            }
        } catch (e: ReflectiveOperationException) {
            Log.w("AudienzzSdkFlutter", "slotTargeting not applied", e)
        }
    }

    private fun mapSetter(target: Any, name: String) = target.javaClass.methods.firstOrNull {
        it.name == name && it.parameterTypes.size == 1 &&
            it.parameterTypes[0].isAssignableFrom(Map::class.java)
    }
}
