import Flutter
import GoogleMobileAds
import AudienzziOSSDK
import class PrebidMobile.AdViewUtils

class FBannerAd: FBaseAd, FAd, FDisposableAd, FFullScreenCoverableAd, FlutterPlatformView, BannerViewDelegate, AppEventDelegate {
    var requestContext = AUAdRequestContext()
    internal var loadGoogle: (AdManagerBannerView, Request) -> Void = { $0.load($1) }

    private let adUnitId: String
    /// Per-ad key-values from Dart (`slotTargeting`); set before `load`.
    var slotTargeting: [String: [String]] = [:]
    /// The SDK's own key-values Dart works out for a remote banner (`au_bp`, `au_sm`).
    var sdkSlotTargeting: [String: [String]] = [:]
    /// This ad replaces one its slot cleared (Dart `clearDistanceDp`); set before `load`.
    var continuesSlot = false
    private let auConfigId: String
    private let sizes: [FAdSize]
    /// Sizes for the Prebid ad unit when they differ from [sizes]; nil or empty means use [sizes].
    private let prebidSizes: [FAdSize]?
    /// False serves GAM-only; a remote banner with no Prebid sizes turns it off.
    private let headerBidding: Bool
    private let adaptiveBannerConfig: [String: Any]?
    private var renderedSize: CGSize?
    private let isAdaptiveSize: Bool

    // ── resizeToPrebidCreative ──────────────────────────────────────────────────────────
    // Ad config flag, on unless the ad config turns it off: when the Prebid creative rendered in a
    // GAM creative of another size, size the banner to the winning hb_size. A 300x250 bid in a
    // 300x600 creative was left smaller and off-centre; a 300x600 bid in a 300x250 one was cut
    // off. A creative GAM served itself keeps GAM's size. Two signals per Google load, either order:
    // GAM's "Prebid" app event, and this load's delivered size. Never act on the event alone
    // before the load: the banner still holds the PREVIOUS creative's size then.
    private let resizeToPrebidCreative: Bool

    /// Ad config `gamConfig.includeFluid`: also ask GAM for the fluid size, next to `sizes` (e.g.
    /// fluid GAM native styles). Prebid is unaffected. A fluid ad spans the slot; the SDK takes only
    /// its height from Google and reports it through `onAdSizeChanged`, like any delivered size.
    private let includeFluid: Bool
    /// Keep the delivered ad across page transitions (gallery ads): paused while its page is away,
    /// resumed on return without a new auction (`AUBannerView.keepsAdAcrossPages`).
    internal let keepsAdAcrossPages: Bool
    /// A gallery slot: Flutter builds and disposes its platform view as the reader swipes, and the
    /// ad must outlive that whether or not it is kept across pages (see `view()`).
    internal let galleryMode: Bool
    /// Read-only, for tests.
    internal var resizesToPrebidCreative: Bool { resizeToPrebidCreative }
    private var prebidCreativeSize: CGSize?
    /// The winning Prebid bid's size for the current auction (hb_size). A seam for tests: the
    /// SDK only lets itself set `lastPrebidCreativeSize`.
    internal lazy var currentPrebidCreativeSize: () -> CGSize? = { [weak self] in
        self?.auBannerView?.lastPrebidCreativeSize
    }
    private var prebidRendered = false
    private var googleLoaded = false
    /// Bumped for every Google request, so a late markup probe cannot act on a newer load.
    private var loadGeneration = 0
    /// The fallback when this load ended without the "Prebid" app event: the Prebid line item's
    /// creative does not always dispatch it (nexx360's do not). Prebid's own finder reads the
    /// winning size out of the creative's markup (`hb_size`), which a creative GAM served itself
    /// does not contain. Answers the Prebid size, or nil. A seam for tests: the real one needs a page.
    internal lazy var findPrebidCreativeSize: (UIView, @escaping (CGSize?) -> Void) -> Void = { view, answer in
        AdViewUtils.findPrebidCreativeSize(view, success: { size in
            answer(size.width > 0 && size.height > 0 ? size : nil)
        }, failure: { _ in answer(nil) })
    }
    /// How long a load's size may wait for the probe before GAM's size is reported anyway.
    internal var probeTimeout: TimeInterval = 1
    /// The probe for the current load has not answered yet: its size is not reported.
    private var probePending = false
    /// GAM's size for this load, held back until it is known whether it is the one to show.
    private var heldSize: CGSize?
    /// The size this Google load shows, once reported (nil until then: a fluid creative's height
    /// arrives after the load, a held size after the probe).
    private var loadSize: CGSize?
    /// This load's `onAdLoaded` reached Dart / its `onAdRendered` was sent.
    private var loadedReported = false
    private var renderedReported = false
    private let isLazyLoad: Bool
    private let smartRefresh: Bool
    /// Scroll-aware loading (lazy banners only). Dart reports the scrolling through
    /// `setLoadGate`, since UIKit cannot see a Flutter scroll. Off unless the ad config turns it on.
    private let scrollAwareLoading: Bool
    private let scrollMinDwellMillis: Int
    /// The viewport gate resolved by Dart. v2 is the directional rule; v1 is
    /// the legacy 20% threshold. Held here so this poll cannot resume a banner
    /// Dart's stricter rule has rejected, which is what made the public v2
    /// switch unobservable on Flutter.
    private let smartRefreshV2: Bool
    private let prefetchMarginPoints: CGFloat
    private let refreshTimeInterval: Double?
    private let adFormat: FAdFormat
    private let apiParameters: [AUApi]
    private let videoProtocols: [AUVideoProtocols]
    private let videoPlacement: AUPlacement
    private let videoPlaybackMethods: [AUVideoPlaybackMethod]
    private let videoBitrate: FVideoBitrate
    private let videoDuration: FVideoDuration
    private let pbAdSlot: String?
    private let gpId: String?
    private let customImpOrtbConfig: String?
    private let pageKey: String?
    private let rootViewController: UIViewController
    var auBannerView: AUBannerView?

    weak var manager: AdInstanceManager?

    private var bannerViewInstance: AdManagerBannerView?

    // MARK: - Flutter smart-refresh visibility polling
    //
    // AUBannerView (VisibleView) detects scroll events via KVO on UIScrollView ancestor
    // contentOffset. Flutter platform views have no UIScrollView in their ancestor chain,
    // so that mechanism never fires. Instead we poll every 0.5 s and pause/resume
    // the SDK-owned refresh controller; Dart also reports viewport/cover state.

    private var smartRefreshTimer: Timer?
    private var smartRefreshWasVisible = false

    // Dart viewport state includes overlays that native geometry cannot see.
    // Publisher pause is a separate native block and is never cleared by this poll.
    private var isViewportPaused = false

    private func startSmartRefreshPolling() {
        smartRefreshTimer?.invalidate()
        smartRefreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkSmartRefreshVisibility()
        }
    }

    private func stopSmartRefreshPolling() {
        smartRefreshTimer?.invalidate()
        smartRefreshTimer = nil
    }

    private func checkSmartRefreshVisibility() {
        // A manual pause wins over geometric visibility — never auto-resume an
        // ad the publisher paused explicitly (e.g. behind an overlay).
        guard !isViewportPaused else { return }
        guard let view = auBannerView, let window = view.window else {
            // View left the window — treat as hidden.
            if smartRefreshWasVisible {
                smartRefreshWasVisible = false
                auBannerView?.pauseSmartRefresh()
            }
            return
        }

        let frameInWindow = window.convert(view.frame, from: view.superview)
        guard frameInWindow.height > 0, frameInWindow.width > 0 else { return }

        let intersection = frameInWindow.intersection(window.bounds)
        // `intersection` is `.null` when the rects are disjoint, and a null
        // rect's height is infinite — so a banner moved off the side of the
        // window used to read as fully visible here.
        guard !intersection.isNull, intersection.width > 0 else {
            if smartRefreshWasVisible {
                smartRefreshWasVisible = false
                auBannerView?.pauseSmartRefresh()
            }
            return
        }
        let isVisible = Self.satisfiesViewportRule(
            adRect: frameInWindow,
            visible: intersection,
            directional: smartRefreshV2
        )

        if isVisible && !smartRefreshWasVisible {
            smartRefreshWasVisible = true
            // Stale-aware resume: if the ad has been off-screen for longer than the
            // refresh interval, fetch demand immediately; otherwise schedule the fetch
            // for the exact remaining time.  Plain resumeAutoRefresh() would always
            // restart the full interval from zero, producing the "timer starts from 0"
            // behaviour the user noticed.
            auBannerView?.resumeSmartRefresh()
        } else if !isVisible && smartRefreshWasVisible {
            smartRefreshWasVisible = false
            auBannerView?.pauseSmartRefresh()
        }
    }

    /// The same rule Dart applies, so the two layers cannot disagree.
    /// v1: at least 20% of the ad's height on screen. v2: the ad's top edge
    /// fully on screen and no more than half its height below the viewport,
    /// matching `ViewUtil.isRefreshEligible` on Android and
    /// `VisibleView.computeRefreshEligible` on iOS.
    internal static func satisfiesViewportRule(
        adRect: CGRect,
        visible: CGRect,
        directional: Bool
    ) -> Bool {
        guard adRect.height > 0 else { return false }
        if !directional {
            return visible.height / adRect.height >= 0.2
        }
        let topOffscreen = visible.minY - adRect.minY
        let bottomOffscreen = adRect.maxY - visible.maxY
        return topOffscreen < 1 && bottomOffscreen <= adRect.height * 0.5
    }

    deinit {
        stopSmartRefreshPolling()
    }

    // MARK: - FDisposableAd

    func dispose() {
        // Stop the polling timer and Prebid auto-refresh, then remove the
        // banner from its superview — removeFromSuperview() is AUBannerView's
        // native destructor. Without this a disposed/refreshing banner keeps
        // firing Prebid auctions invisibly.
        stopSmartRefreshPolling()
        auBannerView?.onAdSizeChanged = nil
        auBannerView?.pauseSmartRefresh()
        auBannerView?.removeFromSuperview()
        auBannerView = nil
        bannerViewInstance = nil
    }

    // MARK: - Manual pause / resume (Dart-driven)
    //
    // Called from the plugin when the Dart visibility layer detects a condition
    // the native geometry poll cannot — most importantly a same-route overlay
    // covering the ad. pause() suppresses the poll and stops Prebid auto-refresh;
    // resume() hands control back to the poll (or resumes directly when smart
    // refresh polling isn't running, e.g. a plain auto-refresh banner).

    /// Publisher pause requested before `load()` built the banner.
    ///
    /// The banner does not exist until load() runs, so forwarding through an optional dropped a
    /// pause installed beforehand — and the banner built afterwards held nothing. Dart sends
    /// `publisherPaused` with creation precisely so an eager banner cannot issue a request the
    /// publisher has already stopped, and that only works if the state is remembered here until
    /// there is something to apply it to.
    private var publisherPaused = false
    private var fullScreenCovered = false

    func pauseAutoRefresh() {
        publisherPaused = true
        syncRefreshPause()
    }

    func resumeAutoRefresh() {
        publisherPaused = false
        syncRefreshPause()
    }

    func setFullScreenCovered(_ covered: Bool) {
        fullScreenCovered = covered
        syncRefreshPause()
    }

    private func syncRefreshPause() {
        // Two owners of one native block. A visibility poll, publisher resume, or interstitial
        // dismissal must never release a pause still owned by the other source.
        if publisherPaused || fullScreenCovered {
            auBannerView?.adUnitConfiguration.stopAutoRefresh()
        } else {
            auBannerView?.adUnitConfiguration.resumeAutoRefresh()
        }
    }

    /// What Dart sees of the reader's scrolling; see `AUBannerView.setHostMotionState`.
    func setLoadGate(hold: Bool, inZone: Bool) {
        auBannerView?.setHostMotionState(hold: hold, inZone: inZone)
    }

    func setViewportVisible(_ visible: Bool) {
        isViewportPaused = !visible
        if !visible {
            smartRefreshWasVisible = false
            auBannerView?.pauseSmartRefresh()
        } else if smartRefresh {
            checkSmartRefreshVisibility()
        } else {
            auBannerView?.resumeSmartRefresh()
        }
    }

    /// Force a fresh auction now, ignoring the stale-aware refresh timing — used
    /// by the `pageImpression` reload broadcast. The Dart layer only calls this
    /// for on-screen banners, so the visibility poll keeps it active afterwards.
    func forceReload() {
        auBannerView?.reloadAd()
    }

    /// The slot came back (Dart refresh on return): a refresh now if the creative is at least
    /// `minSeconds` old and nothing else owns the slot. Dart decided it is back, so it may start
    /// off screen; Dart waits for the screen itself when the return distance is 0.
    func refreshOnReturn(minSeconds: Int) {
        auBannerView?.refreshOnReturn(minSeconds: TimeInterval(minSeconds))
    }

    // MARK: - Init

    init(
        adUnitId: String,
        auConfigId: String,
        sizes: [FAdSize],
        prebidSizes: [FAdSize]? = nil,
        headerBidding: Bool = true,
        isAdaptiveSize: Bool,
        adaptiveBannerConfig: [String: Any]? = nil,
        isLazyLoad: Bool,
        smartRefresh: Bool,
        smartRefreshV2: Bool = false,
        prefetchMarginPoints: CGFloat,
        refreshTimeInterval: Double?,
        adFormat: FAdFormat,
        apiParameters: [AUApi],
        videoProtocols: [AUVideoProtocols],
        videoPlacement: AUPlacement,
        videoPlaybackMethods: [AUVideoPlaybackMethod],
        videoBitrate: FVideoBitrate,
        videoDuration: FVideoDuration,
        pbAdSlot: String?,
        gpId: String?,
        customImpOrtbConfig: String?,
        pageKey: String?,
        rootViewController: UIViewController,
        adId: NSNumber,
        manager: AdInstanceManager,
        resizeToPrebidCreative: Bool = true,
        includeFluid: Bool = false,
        keepsAdAcrossPages: Bool = false,
        galleryMode: Bool = false,
        scrollAwareLoading: Bool = false,
        scrollMinDwellMillis: Int = 1_000
    ) {
        // Not in a fluid slot. Its Google view spans the slot and the SDK reports the slot's width
        // with the creative's height, so a resize to the Prebid size never matches what comes back:
        // every resize made Google announce a size change, which resized again (stack overflow),
        // and the SDK's full-width layout after it changed Google's size again, which Google
        // answers with a request of its own (one Prebid bid served dozens of times, a blank tile).
        // Google already centers a fixed creative inside the fluid view; the native SDK does not
        // resize fluid slots either.
        self.resizeToPrebidCreative = resizeToPrebidCreative && !includeFluid
        self.includeFluid = includeFluid
        self.keepsAdAcrossPages = keepsAdAcrossPages
        self.galleryMode = galleryMode
        self.scrollAwareLoading = scrollAwareLoading
        self.scrollMinDwellMillis = scrollMinDwellMillis
        self.adUnitId = adUnitId
        self.sizes = sizes
        self.prebidSizes = prebidSizes
        self.headerBidding = headerBidding
        self.auConfigId = auConfigId
        self.isAdaptiveSize = isAdaptiveSize
        self.adaptiveBannerConfig = adaptiveBannerConfig
        self.isLazyLoad = isLazyLoad
        self.smartRefresh = smartRefresh
        self.smartRefreshV2 = smartRefreshV2
        self.prefetchMarginPoints = prefetchMarginPoints
        self.refreshTimeInterval = refreshTimeInterval
        self.adFormat = adFormat
        self.apiParameters = apiParameters
        self.videoProtocols = videoProtocols
        self.videoPlacement = videoPlacement
        self.videoPlaybackMethods = videoPlaybackMethods
        self.videoBitrate = videoBitrate
        self.videoDuration = videoDuration
        self.pbAdSlot = pbAdSlot
        self.gpId = gpId
        self.customImpOrtbConfig = customImpOrtbConfig
        self.pageKey = pageKey
        self.rootViewController = rootViewController
        self.manager = manager
        super.init(adId: adId)
    }

    // MARK: - Load

    func load() {
        let mainSize = sizes.first ?? FAdSize(width: 1, height: 1)
        let cgSizes: [CGSize] = sizes.dropFirst().map {
            CGSize(width: $0.width, height: $0.height)
        }

        bannerViewInstance = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: mainSize.width, height: mainSize.height)))
        bannerViewInstance!.adUnitID = adUnitId
        bannerViewInstance!.delegate = self
        // GMA requires a rootViewController on the banner before load(); without it the
        // load can fail and impressions/clicks aren't recorded. This was set on the
        // SDK's own reference banner but missing here — an iOS-only gap (Android needs
        // only a Context, which it has).
        bannerViewInstance!.rootViewController = rootViewController

        var validAdSizes: [NSValue] = [nsValue(for: adSizeFor(cgSize: CGSize(width: mainSize.width, height: mainSize.height)))]

        for cgSize in cgSizes {
            validAdSizes.append(nsValue(for: adSizeFor(cgSize: cgSize)))
        }
        if includeFluid {
            validAdSizes.append(nsValue(for: AdSizeFluid))
        }

        bannerViewInstance!.validAdSizes = validAdSizes

        let request = AdManagerRequest()

        let bannerAdFormat: [AUAdFormat]

        switch adFormat {
        case FAdFormat.banner: bannerAdFormat = [AUAdFormat.banner]
        case FAdFormat.video: bannerAdFormat = [AUAdFormat.video]
        case FAdFormat.bannerAndVideo: bannerAdFormat = [AUAdFormat.banner, AUAdFormat.video]
        }

        // GAM is sized from `sizes`, Prebid from `prebidSizes` — the split AURemoteConfigBannerView
        // makes. A publisher can allow a size in GAM (for direct-sold line items) that they keep out
        // of header bidding; one list for both asked bidders for it anyway. Falls back to `sizes`,
        // because an empty list has no primary size to build the ad unit from. The view's frame
        // below stays on the GAM size: that is what renders, so layout does not move.
        let prebidList = (prebidSizes?.isEmpty == false) ? prebidSizes! : sizes
        let prebidMainSize = prebidList.first ?? mainSize
        let prebidAdditionalSizes: [CGSize] = prebidList.dropFirst().map {
            CGSize(width: $0.width, height: $0.height)
        }

        auBannerView = AUBannerView(
            configId: auConfigId,
            adSize: CGSize(width: prebidMainSize.width, height: prebidMainSize.height),
            adFormats: bannerAdFormat,
            isLazyLoad: isLazyLoad
        )
        // False serves GAM-only: the banner never asks Prebid and reports no bid events. A remote
        // banner with no Prebid sizes turns it off. Must precede createAd, which starts the first load.
        auBannerView?.headerBiddingEnabled = headerBidding
        FSlotTargeting.apply(slotTargeting, to: auBannerView, sdk: sdkSlotTargeting)
        // Before createAd, which is where the first lazy check runs.
        auBannerView?.scrollAwareLoading = scrollAwareLoading
        auBannerView?.scrollMinDwellMillis = scrollMinDwellMillis
        // A Flutter banner lives in the single FlutterViewController, so the native page
        // coordinator cannot tell one route's ads from another's by host identity. Tag the view with
        // the route key reported to pageImpression so it matches by value instead — this is what
        // makes page-scoped release/recreate work for Flutter at all. Must precede createAd, which
        // is where the ad joins the current page.
        if let pageKey { auBannerView?.setScreen(pageKey) }
        auBannerView?.frame = CGRect(origin: .zero, size: CGSize(width: mainSize.width, height: mainSize.height))
        auBannerView?.backgroundColor = .clear
        // A fluid ad takes its width from Google's view, so that view spans the slot.
        auBannerView?.fillsWidthWithAdSubview = includeFluid
        // Before createAd, which is where the ad joins its page.
        auBannerView?.keepsAdAcrossPages = keepsAdAcrossPages
        // Before the first auction: it is reported as a reload of the slot, whose au_slot and
        // hb_refresh_count continue through the shared request context.
        if continuesSlot { auBannerView?.markContinuesSlot() }
        // Flutter owns viewport/cover reporting: UIKit cannot see Flutter's scroll clips or
        // painted overlays. Keep the native viewport gate off and feed the SDK-owned refresh
        // controller through the host pause/resume API instead.
        auBannerView?.smartRefresh = false
        auBannerView?.prefetchMarginPoints = prefetchMarginPoints

        if let customImpOrtbConfig = customImpOrtbConfig {
            auBannerView?.setImpOrtbConfig(ortbConfig: customImpOrtbConfig)
        }

        // AUBannerView.bannerParameters / .videoParameters are Optional and nil
        // by default (unlike AUInterstitialView, which instantiates them). The
        // previous `auBannerView?.bannerParameters?.api = …` optional-chained
        // into nil, so every banner/video signal (API frameworks, protocols,
        // placement, playback, bitrate, duration) was silently dropped from the
        // bid request. Build the parameter objects and assign them whole.
        let bannerParameters = AUBannerParameters()
        bannerParameters.api = apiParameters
        auBannerView?.bannerParameters = bannerParameters

        let videoParameters = AUVideoParameters(mimes: ["video/x-flv", "video/mp4"])
        videoParameters.api = apiParameters
        videoParameters.protocols = videoProtocols
        videoParameters.placement = videoPlacement
        videoParameters.playbackMethod = videoPlaybackMethods
        videoParameters.minBitrate = videoBitrate.min.intValue
        videoParameters.maxBitrate = videoBitrate.max.intValue
        videoParameters.minDuration = videoDuration.min.intValue
        videoParameters.maxDuration = videoDuration.max.intValue
        auBannerView?.videoParameters = videoParameters

        auBannerView?.addAdditionalSize(sizes: prebidAdditionalSizes)
        auBannerView?.adUnitConfiguration.adSlot = pbAdSlot
        auBannerView?.adUnitConfiguration?.setGPID(gpId)

        if let refreshTimeInterval = refreshTimeInterval {
            // refreshTimeInterval is already in milliseconds (sent from Dart as seconds * 1000).
            // setAutoRefreshMillis expects milliseconds — no conversion needed.
            auBannerView?.adUnitConfiguration.setAutoRefreshMillis(time: refreshTimeInterval)
        }

        // Before createAd: the banner requests inside that call for an eager slot, so a pause the
        // publisher installed before this ad existed has to be in place first.
        if publisherPaused || fullScreenCovered {
            auBannerView?.adUnitConfiguration.stopAutoRefresh()
        }

        auBannerView?.requestContext = requestContext
        auBannerView?.onAdSizeChanged = { [weak self] size in
            guard let self, self.auBannerView != nil, size.width > 0, size.height > 0 else { return }
            // Not yet known whether this load shows the Prebid creative: hold GAM's size back
            // instead of reporting it and then the Prebid size (the slot bounced 250 → 600 → 250).
            if self.holdsSize {
                self.heldSize = size
                return
            }
            // This load's own size: safe to correct when the Prebid creative already rendered.
            let effective = self.prebidAdjusted(size) ?? size
            self.report(size: effective)
        }
        if resizeToPrebidCreative {
            // Before createAd: the SDK's handler captures and forwards this delegate.
            bannerViewInstance!.appEventDelegate = self
        }
        auBannerView?.onLoadRequest = { [weak self] gamRequest in
            guard let self, let request = gamRequest as? Request,
                  let bannerView = self.bannerViewInstance else { return }
            self.beginGoogleLoad()
            // The mounted platform view has the publisher's actual available width.
            // Resolve before EVERY Google request, including after orientation changes.
            self.prepareGoogleSize()
            self.loadGoogle(bannerView, request)
        }
        prepareGoogleSize()
        auBannerView?.createAd(
            with: request,
            gamBanner: bannerViewInstance!,
            eventHandler: AUBannerEventHandler(adUnitId: adUnitId, gamView: bannerViewInstance!)
        )

        if smartRefresh {
            startSmartRefreshPolling()
        }
    }

    // MARK: - FlutterPlatformView

    func view() -> UIView {
        guard galleryMode || keepsAdAcrossPages || scrollAwareLoading, let banner = auBannerView else {
            return auBannerView!
        }
        // Flutter removes the platform view's root view from its superview whenever the AdWidget
        // leaves the tree — a gallery tile swiped out of a PageView, or a list slot recycled while
        // `AudienzzBanner` keeps its ad parked (scroll-aware loading). AUBannerView treats
        // `removeFromSuperview()` as its destructor, so handing it to Flutter directly destroyed a
        // kept ad (deregistered from its page, refresh and events gone) the first time its tile was
        // rebuilt. Flutter gets a container instead; the banner stays inside it, detached from the
        // window while no tile shows it, and `dispose()` still destroys it explicitly.
        if banner.superview !== keptAdHost {
            keptAdHost.frame = banner.frame
            banner.frame = keptAdHost.bounds
            banner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            keptAdHost.addSubview(banner)
        }
        return keptAdHost
    }

    /// What Flutter embeds for a gallery, `keepsAdAcrossPages` or scroll-aware banner; see `view()`.
    internal private(set) lazy var keptAdHost: UIView = {
        let host = UIView()
        host.backgroundColor = .clear
        return host
    }()

    // MARK: - Size

    func getPlatformAdSize() -> FAdSize? {
        // Deciding between GAM's size and the Prebid size: nothing to read yet.
        if probePending { return nil }
        guard let size = renderedSize ?? bannerViewInstance?.adSize.size,
              size.width > 0, size.height > 0 else { return nil }
        return FAdSize(width: Int(size.width), height: Int(size.height))
    }

    // Internal so bridge tests can exercise the actual request-size preparation.
    func prepareGoogleSize() {
        guard isAdaptiveSize, let banner = bannerViewInstance else { return }
        let mountedWidth = auBannerView?.window != nil ? auBannerView?.bounds.width : nil
        let available = mountedWidth ?? rootViewController.view.bounds.width
        let customWidth = (adaptiveBannerConfig?["customWidth"] as? NSNumber)?.doubleValue ?? 0
        let width = adaptiveBannerConfig?["widthStrategy"] as? String == "CUSTOM" && customWidth > 0
            ? CGFloat(customWidth) : (available > 0 ? available : UIScreen.main.bounds.width)
        let maxHeight = (adaptiveBannerConfig?["maxHeight"] as? NSNumber)?.doubleValue ?? 0
        let anchored = (adaptiveBannerConfig?["type"] as? String)?.uppercased() == "ANCHORED"
        // ANCHORED used to fall through to inline here. Large anchored, as in the native SDKs and
        // the Android plugin: 50-150 pt, at most 20% of the screen height.
        let adaptive = anchored
            ? largeAnchoredAdaptiveBanner(width: width)
            : maxHeight > 0
                ? inlineAdaptiveBanner(width: width, maxHeight: CGFloat(maxHeight))
                : currentOrientationInlineAdaptiveBanner(width: width)
        // GADBannerView.adSize's setter can issue its own request after a creative has shown.
        // GAM's resize API explicitly does not. Keep the nonzero placeholder on AUBannerView:
        // changing Google's frame here would convert this descriptor back to a fixed size.
        banner.resize(adaptive)
        // validAdSizes is the request's whole `sz`: Google does not add adSize to it, so the
        // adaptive size has to be listed itself, first. The reservation sizes stay so Prebid and
        // direct line items on them keep matching, unless the backend sets
        // `includeReservationSizes: false` (as on Android).
        let reservations = adaptiveBannerConfig?["includeReservationSizes"] as? Bool == false
            ? [] : sizes.map { nsValue(for: adSizeFor(cgSize: CGSize(width: $0.width, height: $0.height))) }
        banner.validAdSizes = [nsValue(for: adaptive)] + reservations
            + (includeFluid ? [nsValue(for: AdSizeFluid)] : [])
    }

    // MARK: - resizeToPrebidCreative

    private func report(size: CGSize, ownLoad: Bool = true) {
        if ownLoad { loadSize = size }
        if renderedSize != size {
            renderedSize = size
            manager?.onAdSizeChanged(ad: self, size: size)
        }
        reportRenderedIfSettled()
    }

    /// Once per Google load, after `onAdLoaded`: the size that load shows, as soon as neither the
    /// markup probe nor a fluid creative's pending height holds it back. A later correction (a
    /// Prebid app event after the probe gave up, an inline adaptive resize) is reported through
    /// `onAdSizeChanged` alone.
    private func reportRenderedIfSettled() {
        guard loadedReported, !renderedReported, !probePending, auBannerView != nil,
              let size = loadSize, size.width > 0, size.height > 0 else { return }
        renderedReported = true
        manager?.onAdRendered(ad: self, size: size)
    }

    /// A new Google request is starting: forget the previous delivery's signals.
    private func beginGoogleLoad() {
        loadGeneration += 1
        probePending = false
        heldSize = nil
        loadSize = nil
        loadedReported = false
        renderedReported = false
        prebidRendered = false
        googleLoaded = false
        prebidCreativeSize = resizeToPrebidCreative ? currentPrebidCreativeSize() : nil
    }

    /// The Prebid creative size to use instead of [delivered], resizing GAM's view to it; nil when
    /// the flag is off, the Prebid creative has not rendered for this load, or the sizes match.
    /// Both directions: smaller fixes the off-centre gap, larger fixes the cut-off creative.
    private func prebidAdjusted(_ delivered: CGSize) -> CGSize? {
        guard resizeToPrebidCreative, prebidRendered, let target = prebidCreativeSize,
              target.width > 0, target.height > 0, target != delivered,
              let banner = bannerViewInstance else { return nil }
        banner.resize(adSizeFor(cgSize: target))
        auBannerView?.setNeedsLayout()
        return target
    }

    // MARK: - AppEventDelegate

    func adView(_ banner: BannerView, didReceiveAppEvent name: String, with info: String?) {
        guard name.caseInsensitiveCompare("Prebid") == .orderedSame else { return }
        prebidRendered = true
        // The probe was still deciding: the event settles it.
        if probePending {
            probePending = false
            settleHeldSize()
            return
        }
        // After this load completed: correct the size already reported. Before it, the size
        // callback for this load applies the correction instead.
        guard googleLoaded, let delivered = renderedSize ?? bannerViewInstance?.adSize.size,
              let target = prebidAdjusted(delivered) else { return }
        report(size: target)
    }

    // MARK: - BannerViewDelegate

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        googleLoaded = true
        if !prebidRendered, resizeToPrebidCreative, prebidCreativeSize != nil {
            // Before onAdLoaded, so a size lookup Dart makes on it sees nothing yet.
            probePrebidCreative()
        } else {
            // The app event may have landed after this load's size callback but before this one.
            settleHeldSize()
        }
        manager?.onAdLoaded(ad: self)
        loadedReported = true
        reportRenderedIfSettled()
    }

    /// GAM's size for this load is held back while it is not known whether the Prebid creative
    /// rendered: before the load completes without the app event, and while the probe runs.
    private var holdsSize: Bool {
        resizeToPrebidCreative && prebidCreativeSize != nil && !prebidRendered && (!googleLoaded || probePending)
    }

    /// Reports this load's size once: the Prebid size when the Prebid creative rendered, GAM's otherwise.
    private func settleHeldSize() {
        let held = heldSize
        heldSize = nil
        // Without a size of this load's own (a fluid creative's height is still to come), the
        // previous creative's size is re-reported for layout only, never as this load's size.
        let own = held ?? loadSize
        guard let delivered = own ?? renderedSize ?? bannerViewInstance?.adSize.size else { return }
        report(size: prebidAdjusted(delivered) ?? delivered, ownLoad: own != nil)
    }

    /// Without the app event: is this load's creative Prebid's? See `findPrebidCreativeSize`. The
    /// load's size is held back until the answer (or `probeTimeout`), then reported once.
    private func probePrebidCreative() {
        guard let banner = bannerViewInstance else { settleHeldSize(); return }
        let generation = loadGeneration
        probePending = true
        let settle: (CGSize?) -> Void = { [weak self] size in
            guard let self, generation == self.loadGeneration, self.probePending,
                  self.auBannerView != nil else { return }
            self.probePending = false
            if let size {
                self.prebidRendered = true
                self.prebidCreativeSize = size
            }
            self.settleHeldSize()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + probeTimeout) { settle(nil) }
        findPrebidCreativeSize(banner, settle)
    }

    func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: any Error) {
        manager?.onAdFailedToLoad(ad: self, error: FAdError(code: 1, message: error.localizedDescription))
    }

    func bannerViewDidRecordClick(_ bannerView: BannerView) {
        manager?.onAdClicked(ad: self)
    }

    func bannerViewDidRecordImpression(_ bannerView: BannerView) {
        manager?.onAdImpression(ad: self)
    }

    func bannerViewWillPresentScreen(_ bannerView: BannerView) {
        manager?.onAdOpened(ad: self)
    }

    // onAdClosed fires once, on actual dismissal. (Previously both
    // will-dismiss and did-dismiss mapped to onAdClosed → duplicate event.)
    func bannerViewDidDismissScreen(_ bannerView: BannerView) {
        manager?.onAdClosed(ad: self)
    }
}
