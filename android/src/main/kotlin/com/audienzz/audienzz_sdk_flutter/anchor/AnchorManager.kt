package com.audienzz.audienzz_sdk_flutter.anchor

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.ViewGroup
import com.audienzz.audienzz_sdk_flutter.ads.implementation.FlutterSlotTargeting
import com.google.android.gms.ads.AdListener
import com.google.android.gms.ads.LoadAdError
import io.flutter.plugin.common.MethodChannel
import org.audienzz.mobile.AudienzzAnchoredBannerView
import org.audienzz.mobile.AudienzzPrebidMobile
import java.lang.ref.WeakReference

/**
 * The anchors Dart's `AudienzzAnchorBanner` widgets asked for. Each one is a native
 * [AudienzzAnchoredBannerView] docked to the activity's content view, so the FlutterView shrinks
 * by its height, or, inline, in the widget's platform view ([AnchorInlineViewFactory]), which Dart
 * sizes from `onInlineHeightChanged`. Dart fetches the ad configs itself, so the one an anchor needs is handed to the
 * native SDK first ([AudienzzPrebidMobile.registerAdConfigs]).
 */
internal class AnchorManager(private val channel: MethodChannel) {

    /** What Dart sent, kept to dock the anchor again on a new activity (configuration change). */
    private data class Request(
        val id: Int,
        val adConfigId: String,
        val pageKey: String?,
        val position: String?,
        val control: String?,
        val collapsible: Boolean?,
        val collapsibleMaxPerSession: Int?,
        val collapsibleMinIntervalSeconds: Int?,
        val closeDuration: String?,
        val showAfterScrollPoints: Double?,
        val showAfterSeconds: Double?,
        val colors: Map<*, *>?,
        val slotTargeting: Map<String, List<String>>,
        val inline: Boolean,
    )

    private var activity: Activity? = null
    private val requests = linkedMapOf<Int, Request>()
    private val anchors = mutableMapOf<Int, AudienzzAnchoredBannerView>()
    private val main = Handler(Looper.getMainLooper())
    /** Inline platform views by anchor id (Dart attaches before Flutter creates the view). */
    private val containers = mutableMapOf<Int, WeakReference<ViewGroup>>()

    fun setActivity(activity: Activity?) {
        if (activity === this.activity) return
        anchors.keys.toList().forEach { undock(it) }
        this.activity = activity
        if (activity != null) requests.values.forEach { dock(it) }
    }

    fun attach(args: Map<*, *>): Boolean {
        val id = (args["anchorId"] as? Number)?.toInt() ?: return false
        val adConfigId = args["adConfigId"] as? String ?: return false
        (args["adConfig"] as? String)?.let { AudienzzPrebidMobile.registerAdConfigs(it) }
        detach(id)
        val request = Request(
            id = id,
            adConfigId = adConfigId,
            pageKey = args["pageKey"] as? String,
            position = args["position"] as? String,
            control = args["control"] as? String,
            collapsible = args["collapsible"] as? Boolean,
            collapsibleMaxPerSession = (args["collapsibleMaxPerSession"] as? Number)?.toInt(),
            collapsibleMinIntervalSeconds = (args["collapsibleMinIntervalSeconds"] as? Number)?.toInt(),
            closeDuration = args["closeDuration"] as? String,
            showAfterScrollPoints = (args["showAfterScrollPoints"] as? Number)?.toDouble(),
            showAfterSeconds = (args["showAfterSeconds"] as? Number)?.toDouble(),
            colors = args["colors"] as? Map<*, *>,
            slotTargeting = readTargeting(args["slotTargeting"]),
            inline = args["inline"] == true,
        )
        requests[id] = request
        dock(request)
        return true
    }

    fun detach(id: Int) {
        requests.remove(id)
        undock(id)
    }

    /** Called by the inline platform view of anchor [id] when Flutter creates it. */
    fun registerInlineContainer(id: Int, container: ViewGroup) {
        containers[id] = WeakReference(container)
        val request = requests[id] ?: return
        if (request.inline && anchors[id] == null) dock(request)
    }

    /** The platform view went away: the anchor leaves it; a new view of the same id docks again. */
    fun unregisterInlineContainer(id: Int, container: ViewGroup) {
        if (containers[id]?.get() !== container) return
        containers.remove(id)
        if (anchors[id]?.parent === container) undock(id)
    }

    fun setCollapsed(id: Int, collapsed: Boolean) {
        anchors[id]?.setCollapsed(collapsed)
    }

    /**
     * Replaces the anchor's slot key-values; applies from its next auction, no re-dock. Kept for a
     * dock on a new activity. Set on the anchor, which hands them to every banner it loads.
     */
    fun setSlotTargeting(id: Int, raw: Any?) {
        val request = requests[id] ?: return
        val targeting = readTargeting(raw)
        requests[id] = request.copy(slotTargeting = targeting)
        FlutterSlotTargeting.apply(anchors[id], targeting, clearing = true)
    }

    fun disposeAll() {
        requests.keys.toList().forEach { detach(it) }
    }

    private fun dock(request: Request) {
        val activity = activity ?: run {
            Log.w(TAG, "No activity yet; anchor ${request.id} docks when one attaches")
            return
        }
        val id = request.id
        val container = if (request.inline) {
            containers[id]?.get() ?: return // docks when its platform view registers
        } else {
            null
        }
        val view = AudienzzAnchoredBannerView(activity, request.adConfigId)
        // Only what the app set: an unset value is left to the backend anchorConfig.
        when (request.position) {
            "top" -> view.position = AudienzzAnchoredBannerView.Position.TOP
            "bottom" -> view.position = AudienzzAnchoredBannerView.Position.BOTTOM
        }
        when (request.control) {
            "none" -> view.controlStyle = AudienzzAnchoredBannerView.ControlStyle.NONE
            "collapse" -> view.controlStyle = AudienzzAnchoredBannerView.ControlStyle.COLLAPSE
            "close" -> view.controlStyle = AudienzzAnchoredBannerView.ControlStyle.CLOSE
        }
        request.collapsible?.let { view.collapsible = it }
        request.collapsibleMaxPerSession?.let { view.collapsibleMaxPerSession = maxOf(0, it) }
        request.collapsibleMinIntervalSeconds?.let {
            view.collapsibleMinIntervalSeconds = maxOf(0, it)
        }
        request.closeDuration?.uppercase()?.let { raw ->
            when (raw) {
                "SESSION" -> view.closeDuration = AudienzzAnchoredBannerView.CloseDuration.SESSION
                "PAGE" -> view.closeDuration = AudienzzAnchoredBannerView.CloseDuration.PAGE
                else -> parseDurationSeconds(raw)?.let {
                    view.closeDuration = AudienzzAnchoredBannerView.CloseDuration.TIMED
                    view.closeDurationSeconds = it
                }
            }
        }
        // Flutter sends 0 when Dart drives the scroll trigger (native cannot see Flutter's scrolling).
        request.showAfterScrollPoints?.let { view.showAfterScrollDp = maxOf(0.0, it).toFloat() }
        request.showAfterSeconds?.let { view.showAfterSeconds = maxOf(0.0, it) }
        view.appearance = appearance(request.colors)
        // Must precede attach, which is where the ad joins the page.
        request.pageKey?.let { view.setScreen(it) }
        // A native SDK without AudienzzAnchoredBannerView.setSlotTargeting ignores them.
        FlutterSlotTargeting.apply(view, request.slotTargeting)

        view.adListener = object : AdListener() {
            override fun onAdLoaded() {
                val size = view.banner?.getAdSize()
                emit(id, "onAdLoaded", mapOf("width" to size?.width, "height" to size?.height))
            }

            override fun onAdFailedToLoad(error: LoadAdError) {
                emit(id, "onAdFailedToLoad", mapOf("code" to error.code, "message" to error.message))
            }

            override fun onAdClicked() = emit(id, "onAdClicked")
            override fun onAdOpened() = emit(id, "onAdOpened")
            override fun onAdClosed() = emit(id, "onAdClosed")
            override fun onAdImpression() = emit(id, "onAdImpression")
        }
        view.onAdSizeChanged = { size ->
            emit(id, "onAdSizeChanged", mapOf("width" to size.width, "height" to size.height))
        }
        view.onCollapseChanged = { emit(id, "onCollapseChanged", mapOf("collapsed" to it)) }
        view.onClose = { emit(id, "onClose") }

        anchors[id] = view
        if (container != null) {
            val density = activity.resources.displayMetrics.density
            view.onInsetChanged = { px ->
                emit(id, "onInlineHeightChanged", mapOf("height" to px / density.toDouble()))
            }
            view.attachInline(container)
        } else {
            view.attach(activity)
        }
    }

    private fun undock(id: Int) {
        val view = anchors.remove(id) ?: return
        view.adListener = null
        view.onAdSizeChanged = null
        view.onCollapseChanged = null
        view.onClose = null
        view.onInsetChanged = null
        view.detach()
    }

    @Suppress("UNCHECKED_CAST")
    private fun readTargeting(raw: Any?): Map<String, List<String>> =
        FlutterSlotTargeting.read((raw as? Map<*, *>)?.filterKeys { it is String } as? Map<String, Any?>)

    private fun appearance(colors: Map<*, *>?) = AudienzzAnchoredBannerView.Appearance().apply {
        fun color(key: String): AudienzzAnchoredBannerView.AnchorColor? {
            val pair = colors?.get(key) as? Map<*, *> ?: return null
            return AudienzzAnchoredBannerView.AnchorColor.fromHex(
                pair["light"] as? String,
                pair["dark"] as? String,
            )
        }
        background = color("background")
        hairline = color("hairline")
        tab = color("tab")
        icon = color("icon")
    }

    private fun emit(id: Int, event: String, extra: Map<String, Any?> = emptyMap()) {
        val args = mapOf("anchorId" to id, "eventName" to event) + extra
        main.post { channel.invokeMethod(ON_ANCHOR_EVENT, args) }
    }

    companion object {
        private const val TAG = "AudienzzAnchor"
        private const val ON_ANCHOR_EVENT = "onAnchorEvent"
    }

    /** `30m`, `24h`, `7d` -> seconds; null for anything else. */
    private fun parseDurationSeconds(raw: String): Long? {
        val n = raw.dropLast(1).trim().toDoubleOrNull()?.takeIf { it > 0 } ?: return null
        val unit = when (raw.last()) { 'M' -> 60.0; 'H' -> 3600.0; 'D' -> 86400.0; else -> return null }
        return (n * unit).toLong()
    }
}
