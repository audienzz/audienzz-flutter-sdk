package com.audienzz.audienzz_sdk_flutter.anchor

import android.content.Context
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * The platform view of an inline `AudienzzAnchorBanner`: an empty container the anchor of the same
 * id (creation params) is attached into, once both exist.
 */
internal class AnchorInlineViewFactory(private val manager: AnchorManager) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val id = (args as? Number)?.toInt()
        // Clips to its bounds (the default): the anchor reports its height before Dart resizes
        // the view.
        val container = FrameLayout(context)
        if (id != null) manager.registerInlineContainer(id, container)
        return object : PlatformView {
            override fun getView(): View = container

            override fun dispose() {
                if (id != null) manager.unregisterInlineContainer(id, container)
            }
        }
    }
}
