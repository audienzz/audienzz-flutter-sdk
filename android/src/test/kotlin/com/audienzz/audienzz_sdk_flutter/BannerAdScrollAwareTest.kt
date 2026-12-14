package com.audienzz.audienzz_sdk_flutter

import com.audienzz.audienzz_sdk_flutter.ads.implementation.BannerAd
import io.mockk.*
import org.audienzz.mobile.original.AudienzzAdViewHandler
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/**
 * The receiving side of scroll-aware loading: the ad config setting reaches the native handler
 * before it loads, and Dart's hold / in-zone reports reach `setHostMotionState`.
 */
@RunWith(RobolectricTestRunner::class)
class BannerAdScrollAwareTest {

    private lateinit var events: MutableList<String>

    @Before
    fun setUp() {
        events = mutableListOf()
        mockkConstructor(AudienzzAdViewHandler::class)
        every { anyConstructed<AudienzzAdViewHandler>().scrollAwareLoading = any() } answers {
            events += "scrollAware=${firstArg<Boolean>()}"
        }
        every { anyConstructed<AudienzzAdViewHandler>().scrollMinDwellMillis = any() } answers {
            events += "dwell=${firstArg<Long>()}"
        }
        every { anyConstructed<AudienzzAdViewHandler>().setScreen(any()) } just Runs
        every { anyConstructed<AudienzzAdViewHandler>().load(any(), any(), any(), any()) } answers {
            events += "load"
        }
        every { anyConstructed<AudienzzAdViewHandler>().setHostMotionState(any(), any()) } answers {
            events += "gate hold=${firstArg<Boolean>()} inZone=${secondArg<Boolean>()}"
        }
    }

    @After
    fun tearDown() = unmockkAll()

    private fun banner(scrollAware: Boolean) = BannerAd(
        adUnitId = "/1234/test",
        auConfigId = "test",
        adSizes = listOf(com.google.android.gms.ads.AdSize(300, 250)),
        isAdaptiveSize = false,
        isLazyLoad = true,
        smartRefresh = true,
        prefetchMarginDp = 200,
        refreshTimeInterval = 0,
        adFormat = com.audienzz.audienzz_sdk_flutter.entities.AdFormat.BANNER,
        apiParameters = emptyList(),
        videoProtocols = emptyList(),
        videoPlacement = org.audienzz.mobile.AudienzzSignals.Placement.InBanner,
        playbackMethods = emptyList(),
        videoBitrate = com.audienzz.audienzz_sdk_flutter.entities.VideoBitrate(300, 1500),
        videoDuration = com.audienzz.audienzz_sdk_flutter.entities.VideoDuration(1, 30),
        bannerPbAdSlot = null,
        gpId = null,
        customImpOrtbConfig = null,
        pageKey = "page",
        adListener = null,
        context = RuntimeEnvironment.getApplication(),
        scrollAwareLoading = scrollAware,
        scrollMinDwellMillis = 800L,
    )

    @Test
    fun `the setting reaches the handler before it loads`() {
        banner(scrollAware = true).load()
        assertEquals(listOf("scrollAware=true", "dwell=800", "load"), events)
    }

    @Test
    fun `off by default for a banner that does not ask for it`() {
        banner(scrollAware = false).load()
        assertEquals("scrollAware=false", events.first())
    }

    @Test
    fun `dart's gate reports reach the handler`() {
        val ad = banner(scrollAware = true)
        ad.load()
        ad.setLoadGate(hold = true, inZone = true)
        ad.setLoadGate(hold = false, inZone = false)
        assertEquals(
            listOf("gate hold=true inZone=true", "gate hold=false inZone=false"),
            events.filter { it.startsWith("gate") },
        )
    }
}
