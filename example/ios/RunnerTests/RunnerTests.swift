import Flutter
import UIKit
import XCTest
import GoogleMobileAds
import AudienzziOSSDK
@testable import audienzz_sdk_flutter

final class RunnerTests: XCTestCase {
    final class Messenger: NSObject, FlutterBinaryMessenger {
        var calls: [FlutterMethodCall] = []
        var sentOnMainThread: [Bool] = []
        func send(onChannel channel: String, message: Data?) {
            guard let message else { return }
            calls.append(FlutterStandardMethodCodec(readerWriter: AdReaderWriter()).decodeMethodCall(message))
            sentOnMainThread.append(Thread.isMainThread)
        }
        func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
            send(onChannel: channel, message: message)
            callback?(nil)
        }
        func setMessageHandlerOnChannel(_ channel: String,
                                       binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection { 1 }
        func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
    }

    final class Banner: FBaseAd, FAd, FFullScreenCoverableAd {
        var covered = false
        var coveredWhenLoaded: Bool?
        func load() { coveredWhenLoaded = covered }
        func setFullScreenCovered(_ covered: Bool) { self.covered = covered }
    }

    final class GoogleAd: NSObject, FullScreenPresentingAd {
        weak var fullScreenContentDelegate: FullScreenContentDelegate?
    }

    var messenger: Messenger!
    var manager: AdInstanceManager!
    var banner: Banner!
    var interstitial: FInterstitialAd!
    var google: GoogleAd!
    var reports: [(String, String)] = []

    override func setUp() {
        super.setUp()
        messenger = Messenger()
        manager = AdInstanceManager(binaryMessenger: messenger)
        banner = Banner(adId: 1)
        manager.loadAd(ad: banner)
        manager.reportPage = { [unowned self] id, name in
            reports.append((id, name))
        }
        manager.pageImpression(pageId: "route-1", name: "Article")
        reports.removeAll()
        interstitial = FInterstitialAd(adUnitId: "/test", auConfigId: "test",
            minSizePercentage: FMinSizePercentage(width: 80, height: 80),
            videoProtocols: [], videoPlacement: .Interstitial, videoPlaybackMethods: [],
            videoBitrate: FVideoBitrate(min: 0, max: 0), videoDuration: FVideoDuration(min: 0, max: 0),
            pbAdSlot: nil, gpId: nil, adId: 2, sizes: nil, customImpOrtbConfig: nil,
            rootViewController: UIViewController(), manager: manager)
        google = GoogleAd()
    }

    override func tearDown() {
        interstitial.adDidDismissFullScreenContent(google)
        interstitial.dispose()
        manager.disposeAllAds()
        interstitial = nil; manager = nil; banner = nil; google = nil
        reports = []
        super.tearDown()
    }

    func testRealInterstitialDelegatesReleaseCoverWithoutReportingAnotherPage() {
        for _ in 0..<3 {
            interstitial.adWillPresentFullScreenContent(google)
            XCTAssertTrue(banner.covered)
            interstitial.adDidDismissFullScreenContent(google)
            XCTAssertTrue(reports.isEmpty)
            XCTAssertFalse(banner.covered)
            interstitial.adDidDismissFullScreenContent(google)
            XCTAssertTrue(reports.isEmpty)
        }
    }

    func testNativeDiagnosticsReachDartOnceOnMainAndRestoreTheSinkOnDisable() {
        let originalSink = AUDiagnostics.sink
        let wasEnabled = Audienzz.shared.diagnosticsEnabled
        var fallback: [String] = []
        AUDiagnostics.sink = { fallback.append($0) }
        let plugin = AudienzzSdkFlutterPlugin(binaryMessenger: messenger)
        func enable(_ enabled: Bool) {
            plugin.handle(FlutterMethodCall(methodName: "setDiagnosticsEnabled",
                arguments: ["enabled": enabled])) { _ in }
        }
        defer {
            enable(false)
            AUDiagnostics.sink = originalSink
            Audienzz.shared.diagnosticsEnabled = wasEnabled
        }
        enable(true)
        enable(true) // Must not stack forwarding sinks on repeated initialization.
        let line = "AUDZ slot blank config=test"
        let forwarded = expectation(description: "background log forwarded on main")
        DispatchQueue.global().async {
            AUDiagnostics.sink(line)
            DispatchQueue.main.async { forwarded.fulfill() }
        }
        wait(for: [forwarded], timeout: 2)
        XCTAssertEqual(messenger.calls.map(\.method), ["onDiagnosticLog"])
        XCTAssertEqual(messenger.calls.first?.arguments as? String, line)
        XCTAssertEqual(messenger.sentOnMainThread, [true])
        XCTAssertTrue(fallback.isEmpty, "Only Dart prints, avoiding duplicate console lines")

        AUDiagnostics.sink("AUDZ slot reveal config=test") // pending main-thread forwarding
        enable(false)
        AUDiagnostics.sink("restored sink")
        let drained = expectation(description: "disabled forwarding drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertEqual(messenger.calls.count, 1, "Disabling also drops queued diagnostics")
        XCTAssertEqual(fallback, ["restored sink"])
    }

    func testDiagnosticForwardingDoesNotRetainThePluginOrReplaceTheSinkAfterTeardown() {
        let originalSink = AUDiagnostics.sink
        let wasEnabled = Audienzz.shared.diagnosticsEnabled
        defer {
            AUDiagnostics.sink = originalSink
            Audienzz.shared.diagnosticsEnabled = wasEnabled
        }
        var fallback: [String] = []
        AUDiagnostics.sink = { fallback.append($0) }
        var plugin: AudienzzSdkFlutterPlugin? = AudienzzSdkFlutterPlugin(binaryMessenger: messenger)
        weak var weakPlugin = plugin
        plugin?.handle(FlutterMethodCall(methodName: "setDiagnosticsEnabled",
            arguments: ["enabled": true])) { _ in }
        plugin = nil
        XCTAssertNil(weakPlugin)
        AUDiagnostics.sink("restored after teardown")
        XCTAssertEqual(fallback, ["restored after teardown"])
        XCTAssertTrue(messenger.calls.isEmpty)
    }

    func testBannersCreatedDuringPresentationAreHeldBeforeTheirFirstLoad() {
        interstitial.adWillPresentFullScreenContent(google)
        let lateBanner = Banner(adId: 3)
        manager.loadAd(ad: lateBanner)
        XCTAssertEqual(lateBanner.coveredWhenLoaded, true)
        interstitial.adDidDismissFullScreenContent(google)
        XCTAssertFalse(lateBanner.covered)
    }

    func testNavigationWhilePresentedDoesNotReclaimTheOldPage() {
        interstitial.adWillPresentFullScreenContent(google)
        manager.pageImpression(pageId: "route-2", name: "Settings")
        interstitial.adDidDismissFullScreenContent(google)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.0, "route-2")
        XCTAssertFalse(banner.covered)
    }

    func testDismissalDoesNotRequireAStoredBridgePage() {
        interstitial.adWillPresentFullScreenContent(google)
        interstitial.adDidDismissFullScreenContent(google)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertFalse(banner.covered)
    }

    func testFailedPresentationReleasesTheCoverWithoutAFalsePageReturn() {
        interstitial.adWillPresentFullScreenContent(google)
        interstitial.ad(google, didFailToPresentFullScreenContentWithError: NSError(domain: "test", code: 1))
        XCTAssertFalse(banner.covered)
        XCTAssertTrue(reports.isEmpty)
    }

    /// Scroll-aware loading: the ad config setting reaches the native banner before createAd runs
    /// its first lazy check, and is off for a banner that does not ask for it.
    func testScrollAwareSettingReachesTheNativeBanner() throws {
        func banner(scrollAware: Bool, id: NSNumber) -> FBannerAd {
            FBannerAd(adUnitId: "/test", auConfigId: "test",
                sizes: [FAdSize(width: 300, height: 250)], isAdaptiveSize: false, isLazyLoad: true,
                smartRefresh: false, prefetchMarginPoints: 200, refreshTimeInterval: nil,
                adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
                videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
                videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
                customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
                adId: id, manager: manager, scrollAwareLoading: scrollAware, scrollMinDwellMillis: 800)
        }
        let on = banner(scrollAware: true, id: 61)
        defer { on.dispose() }
        on.pauseAutoRefresh()
        on.load()
        let native = try XCTUnwrap(on.auBannerView)
        XCTAssertTrue(native.scrollAwareLoading)
        XCTAssertEqual(native.scrollMinDwellMillis, 800)
        // Dart's reports go to the host API; a hold then a release in range must be accepted.
        on.setLoadGate(hold: true, inZone: true)
        on.setLoadGate(hold: false, inZone: true)

        let off = banner(scrollAware: false, id: 62)
        defer { off.dispose() }
        off.pauseAutoRefresh()
        off.load()
        XCTAssertFalse(try XCTUnwrap(off.auBannerView).scrollAwareLoading)
    }

    /// Flutter moves its platform view out of and into hosts when a list recycles the widget.
    /// `AUBannerView.removeFromSuperview()` is the SDK's destructor, so with scroll-aware loading
    /// (where `AudienzzBanner` parks recycled ads) the banner must never be the view Flutter moves:
    /// a parked banner would come back destroyed.
    func testFlutterMovesAHostViewNotTheBanner() throws {
        let ad = FBannerAd(adUnitId: "/test", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250)], isAdaptiveSize: false, isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 200, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: 63, manager: manager, scrollAwareLoading: true)
        defer { ad.dispose() }
        ad.pauseAutoRefresh()
        ad.load()
        let banner = try XCTUnwrap(ad.auBannerView)
        let host = ad.view()
        XCTAssertFalse(host === banner, "Flutter must be handed a container, not the banner")
        XCTAssertTrue(banner.superview === host)

        // First mount, then the list disposes the widget and builds it again in a new host.
        let firstInterceptor = UIView()
        firstInterceptor.addSubview(host)
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 250)
        host.layoutIfNeeded()
        XCTAssertEqual(banner.frame, host.bounds, "the banner fills the platform view")
        firstInterceptor.removeFromSuperview()
        host.removeFromSuperview()
        let secondInterceptor = UIView()
        secondInterceptor.addSubview(ad.view())
        XCTAssertTrue(banner.superview === host, "the banner never left its container")
        XCTAssertTrue(ad.auBannerView === banner)
    }

    func testAdaptiveGoogleRequestUsesMountedWidthAndRetainsNonzeroPlaceholder() throws {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        let ad = FBannerAd(adUnitId: "/test", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250)], isAdaptiveSize: true, isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: host,
            adId: 40, manager: manager)
        defer { ad.dispose(); window.isHidden = true }
        ad.pauseAutoRefresh() // No live auctions: exercise only the installed bridge handoff.
        var widths: [CGFloat] = []
        ad.loadGoogle = { google, _ in
            widths.append(google.adSize.size.width)
            XCTAssertEqual(google.adSize.size.height, 0, "must be inline adaptive, not the fixed 300x250")
            XCTAssertEqual(nsValue(for: google.adSize),
                           nsValue(for: currentOrientationInlineAdaptiveBanner(width: google.adSize.size.width)))
            // validAdSizes is the request's `sz`: the adaptive size must be in it (first), the
            // fixed reservation size stays.
            XCTAssertEqual(google.validAdSizes?.count, 2)
            XCTAssertEqual(google.validAdSizes?.first, nsValue(for: google.adSize))
            XCTAssertEqual(google.validAdSizes?.last, nsValue(for: adSizeFor(cgSize: CGSize(width: 300, height: 250))))
            // Model the native delegate resizing to a returned creative. The next request
            // must restore the adaptive descriptor without using the request-triggering setter.
            google.resize(adSizeFor(cgSize: CGSize(width: google.adSize.size.width, height: 140)))
        }
        ad.load()
        let native = try XCTUnwrap(ad.auBannerView)
        XCTAssertGreaterThan(native.frame.height, 0, "lazy geometry must exist before a response")
        host.view.addSubview(native)
        native.frame = CGRect(x: 0, y: 100, width: 280, height: 250)
        let callback = try XCTUnwrap(native.onLoadRequest)
        callback(AdManagerRequest())
        XCTAssertGreaterThan(native.bounds.height, 0, "only the host owns the lazy placeholder")
        native.frame.size.width = 360
        callback(AdManagerRequest())
        XCTAssertEqual(widths, [280, 360], "every handoff re-reads the mounted width")
        // Exercise the installed bridge callback AFTER load, as Google's size delegate can fire.
        manager.onAdLoaded(ad: ad)
        messenger.calls.removeAll()
        let sizeCallback = try XCTUnwrap(native.onAdSizeChanged)
        sizeCallback(CGSize(width: 280, height: 140))
        let event = try XCTUnwrap(messenger.calls.last?.arguments as? [String: Any])
        XCTAssertEqual(event["eventName"] as? String, "onAdSizeChanged")
        XCTAssertEqual(event["adId"] as? NSNumber, 40)
        XCTAssertEqual(event["width"] as? Int, 280)
        XCTAssertEqual(event["height"] as? Int, 140)
        sizeCallback(CGSize(width: 280, height: 140))
        sizeCallback(.zero)
        XCTAssertEqual(messenger.calls.count, 1, "No duplicate or zero-size notifications")
        let rendered = try XCTUnwrap(ad.getPlatformAdSize())
        XCTAssertEqual(rendered.height, 140, "Dart needs the creative's height, not the zero-height descriptor")
        ad.dispose()
        sizeCallback(CGSize(width: 280, height: 200))
        XCTAssertEqual(messenger.calls.count, 1, "A retired banner must not notify Dart")
    }

    func testAdaptiveWithoutReservationSizesRequestsOnlyTheAdaptiveSize() throws {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        let ad = FBannerAd(adUnitId: "/test", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250), FAdSize(width: 320, height: 50)],
            isAdaptiveSize: true,
            adaptiveBannerConfig: ["enabled": true, "type": "INLINE", "maxHeight": 600,
                                   "includeReservationSizes": false],
            isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: host,
            adId: 41, manager: manager)
        defer { ad.dispose(); window.isHidden = true }
        ad.pauseAutoRefresh()
        var requested: [NSValue] = []
        ad.loadGoogle = { google, _ in requested = google.validAdSizes ?? [] }
        ad.load()
        let native = try XCTUnwrap(ad.auBannerView)
        host.view.addSubview(native)
        native.frame = CGRect(x: 0, y: 100, width: 320, height: 250)
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        XCTAssertEqual(requested, [nsValue(for: inlineAdaptiveBanner(width: 320, maxHeight: 600))])
    }

    func testAnchoredConfigRequestsTheLargeAnchoredSizeFirst() throws {
        // ANCHORED used to fall through to inline on iOS. Large anchored, as in the native SDKs and
        // the Android plugin; the fixed sizes stay behind it.
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        let ad = FBannerAd(adUnitId: "/test", auConfigId: "test",
            sizes: [FAdSize(width: 320, height: 50), FAdSize(width: 320, height: 100)],
            isAdaptiveSize: true,
            adaptiveBannerConfig: ["enabled": true, "type": "ANCHORED", "widthStrategy": "FULL_WIDTH"],
            isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: host,
            adId: 42, manager: manager)
        defer { ad.dispose(); window.isHidden = true }
        ad.pauseAutoRefresh()
        var requested: [NSValue] = []
        ad.loadGoogle = { google, _ in requested = google.validAdSizes ?? [] }
        ad.load()
        let native = try XCTUnwrap(ad.auBannerView)
        host.view.addSubview(native)
        native.frame = CGRect(x: 0, y: 100, width: 390, height: 50)
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        let anchored = largeAnchoredAdaptiveBanner(width: 390)
        XCTAssertEqual(requested, [nsValue(for: anchored),
                                   nsValue(for: adSizeFor(cgSize: CGSize(width: 320, height: 50))),
                                   nsValue(for: adSizeFor(cgSize: CGSize(width: 320, height: 100)))])
        XCTAssertGreaterThan(anchored.size.height, 0, "an anchored size has its height up front")
        XCTAssertNotEqual(requested.first, nsValue(for: currentOrientationInlineAdaptiveBanner(width: 390)))
    }

    // MARK: includeFluid — GAM's fluid size next to the fixed sizes; Prebid keeps its own

    private func fluidBanner(includeFluid: Bool, adId: NSNumber) -> (FBannerAd, () -> AdManagerBannerView?) {
        let ad = FBannerAd(adUnitId: "/96628199/multi-size", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250), FAdSize(width: 320, height: 50)],
            isAdaptiveSize: false, isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: adId, manager: manager, includeFluid: includeFluid)
        ad.pauseAutoRefresh() // No live auctions: drive the installed callbacks directly.
        var google: AdManagerBannerView?
        ad.loadGoogle = { view, _ in google = view }
        ad.load()
        return (ad, { google })
    }

    private func requestsFluid(_ google: AdManagerBannerView) -> Bool {
        (google.validAdSizes ?? []).contains { isAdSizeFluid(size: adSizeFor(nsValue: $0)) }
    }

    func testFluidIsRequestedOnlyWhenTheAdConfigAsks() throws {
        for includeFluid in [false, true] {
            let (ad, google) = fluidBanner(includeFluid: includeFluid, adId: includeFluid ? 61 : 60)
            defer { ad.dispose() }
            try XCTUnwrap(ad.auBannerView?.onLoadRequest)(AdManagerRequest())
            let view = try XCTUnwrap(google())
            XCTAssertEqual(requestsFluid(view), includeFluid)
            XCTAssertEqual(view.validAdSizes?.count, includeFluid ? 3 : 2, "the fixed sizes stay")
            XCTAssertEqual(ad.auBannerView?.fillsWidthWithAdSubview, includeFluid,
                           "a fluid ad takes its width from Google's view, so that view spans the slot")
        }
    }

    func testGalleryAdsAskTheSdkToKeepTheirAdAcrossPages() throws {
        for keeps in [false, true] {
            let ad = FBannerAd(adUnitId: "/96628199/multi-size", auConfigId: "test",
                sizes: [FAdSize(width: 300, height: 250)],
                isAdaptiveSize: false, isLazyLoad: false,
                smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
                adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
                videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
                videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
                customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
                adId: keeps ? 71 : 70, manager: manager, keepsAdAcrossPages: keeps)
            defer { ad.dispose() }
            ad.pauseAutoRefresh()
            ad.loadGoogle = { _, _ in }
            ad.load()
            XCTAssertEqual(ad.auBannerView?.keepsAdAcrossPages, keeps)
        }
    }

    func testAGalleryAdThatReloadsOnReturnStillSurvivesItsPlatformViewBeingRemoved() throws {
        // `config.refreshOnBack`: not kept across pages, but still a gallery slot whose tile
        // Flutter builds and disposes as the reader swipes.
        let ad = FBannerAd(adUnitId: "/96628199/multi-size", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250)],
            isAdaptiveSize: false, isLazyLoad: false,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: 73, manager: manager, keepsAdAcrossPages: false, galleryMode: true)
        defer { ad.dispose() }
        ad.pauseAutoRefresh()
        ad.loadGoogle = { _, _ in }
        ad.load()
        let banner = try XCTUnwrap(ad.auBannerView)
        XCTAssertFalse(banner.keepsAdAcrossPages)
        let tile = UIView()
        tile.addSubview(ad.view())
        XCTAssertFalse(ad.view() === banner, "Flutter embeds a container, not the banner")
        ad.view().removeFromSuperview()
        XCTAssertTrue(banner.superview === ad.view(), "the banner was not removed, so not destroyed")
    }

    func testAKeptAdSurvivesItsPlatformViewBeingRemoved() throws {
        let ad = FBannerAd(adUnitId: "/96628199/multi-size", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250)],
            isAdaptiveSize: false, isLazyLoad: false,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: 72, manager: manager, keepsAdAcrossPages: true)
        defer { ad.dispose() }
        ad.pauseAutoRefresh()
        ad.loadGoogle = { _, _ in }
        ad.load()
        let banner = try XCTUnwrap(ad.auBannerView)
        let tile = UIView()

        // A gallery tile shows it, is swiped away (Flutter removes the embedded view), and is
        // built again.
        tile.addSubview(ad.view())
        XCTAssertFalse(ad.view() === banner, "Flutter embeds a container, not the banner")
        ad.view().removeFromSuperview()
        // `removeFromSuperview()` on the banner itself is AUBannerView's destructor; it must not
        // have run, so the banner is still where it was.
        XCTAssertTrue(banner.superview === ad.view(), "the banner was not removed, so not destroyed")
        tile.addSubview(ad.view())
        XCTAssertTrue(banner.superview === ad.view(), "the same banner is shown again")
    }

    func testFluidCreativeReportsTheSlotWidthAndTheCreativeHeight() throws {
        let (ad, google) = fluidBanner(includeFluid: true, adId: 62)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        native.frame = CGRect(x: 0, y: 0, width: 390, height: 250) // Flutter sizes the slot.
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        let view = try XCTUnwrap(google())
        messenger.calls.removeAll()
        // What the SDK hands on for a fluid creative: the slot's width, the creative's height
        // (its own tests in audienzz-ios-sdk#68 cover how it gets there from Google's callbacks).
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 390, height: 410))
        ad.bannerViewDidReceiveAd(view)
        XCTAssertEqual(reportedHeights(), [410])
        XCTAssertEqual(ad.getPlatformAdSize()?.width, 390)
        XCTAssertEqual(ad.getPlatformAdSize()?.height, 410)
        native.layoutIfNeeded()
        XCTAssertEqual(view.frame.width, 390, "Google's view spans the slot")
    }

    // MARK: resizeToPrebidCreative — a 300x250 Prebid bid rendered in a 300x600 GAM creative

    private var probes: [(CGSize?) -> Void] = []

    private func prebidResizeBanner(enabled: Bool, adId: NSNumber,
                                    prebidSize: CGSize = CGSize(width: 300, height: 250),
                                    includeFluid: Bool = false) -> FBannerAd {
        let ad = FBannerAd(adUnitId: "/96628199/multi-size", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250), FAdSize(width: 300, height: 600)],
            isAdaptiveSize: false, isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: adId, manager: manager, resizeToPrebidCreative: enabled, includeFluid: includeFluid)
        ad.pauseAutoRefresh() // No live auctions: drive the installed callbacks directly.
        ad.loadGoogle = { _, _ in }
        ad.currentPrebidCreativeSize = { prebidSize }
        ad.findPrebidCreativeSize = { [weak self] _, found in self?.probes.append(found) }
        ad.load()
        return ad
    }

    private func reportedHeights() -> [Int] {
        messenger.calls.compactMap { call in
            guard let args = call.arguments as? [String: Any],
                  args["eventName"] as? String == "onAdSizeChanged" else { return nil }
            return args["height"] as? Int
        }
    }

    func testPrebidEventBeforeLoadReportsOnlyThePrebidSize() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 50)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        ad.adView(google, didReceiveAppEvent: "Prebid", with: nil)
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(reportedHeights(), [250])
        XCTAssertEqual(ad.getPlatformAdSize()?.height, 250)
    }

    func testPrebidEventAfterLoadCorrectsTheReportedSize() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 51)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(reportedHeights(), [], "GAM's 300x600 is held back, never reported")
        XCTAssertNil(ad.getPlatformAdSize(), "nothing to read while undecided")
        ad.adView(google, didReceiveAppEvent: "Prebid", with: nil)
        XCTAssertEqual(reportedHeights(), [250])
    }

    func testGamOwnCreativeAndDisabledFlagKeepGamSize() throws {
        for enabled in [true, false] {
            let ad = prebidResizeBanner(enabled: enabled, adId: enabled ? 52 : 53)
            let native = try XCTUnwrap(ad.auBannerView)
            let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
            messenger.calls.removeAll()
            try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
            if !enabled { ad.adView(google, didReceiveAppEvent: "Prebid", with: nil) }
            try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
            ad.bannerViewDidReceiveAd(google)
            if enabled { probes.last?(nil) } // no hb_size in the page
            XCTAssertEqual(reportedHeights(), [600], "enabled=\(enabled)")
            ad.dispose()
        }
    }

    /// A 300x600 bid GAM rendered in a 300x250 creative was cut off.
    func testLargerPrebidCreativeGrowsTheBannerInsteadOfBeingCut() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 55, prebidSize: CGSize(width: 300, height: 600))
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 250)))
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        ad.adView(google, didReceiveAppEvent: "Prebid", with: nil)
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 250))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(reportedHeights(), [600])
        XCTAssertEqual(ad.getPlatformAdSize()?.height, 600)
    }

    /// SV ePaper (fluid out-of-page unit, Prebid 320x50 win, 637pt tile): resizing Google's view to
    /// the Prebid size fought the SDK's full-width fluid layout. Each resize made Google announce a
    /// size, the SDK reported tile width x height, which differed again (stack overflow on the
    /// simulator); on devices Google re-requested the ad after every size change instead.
    func testAFluidSlotNeverResizesGooglesViewToThePrebidCreative() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 63, prebidSize: CGSize(width: 320, height: 50),
                                    includeFluid: true)
        defer { ad.dispose() }
        XCTAssertFalse(ad.resizesToPrebidCreative)
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 320, height: 50)))
        probes.removeAll()
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 637, height: 50)) // tile width x creative height
        ad.bannerViewDidReceiveAd(google)
        ad.adView(google, didReceiveAppEvent: "Prebid", with: nil)
        XCTAssertEqual(google.adSize.size, CGSize(width: 320, height: 50), "Google's size is left alone")
        XCTAssertEqual(probes.count, 0, "nothing to decide: no markup probe")
        XCTAssertEqual(reportedHeights(), [50])
        XCTAssertEqual(ad.getPlatformAdSize()?.width, 637)
    }

    func testResizeIsOnUnlessTurnedOff() {
        let ad = FBannerAd(adUnitId: "/1/x", auConfigId: "x", sizes: [FAdSize(width: 300, height: 250)],
            isAdaptiveSize: false, isLazyLoad: true, smartRefresh: false, prefetchMarginPoints: 0,
            refreshTimeInterval: nil, adFormat: .banner, apiParameters: [], videoProtocols: [],
            videoPlacement: .InBanner, videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: nil, rootViewController: UIViewController(),
            adId: 56, manager: manager)
        XCTAssertTrue(ad.resizesToPrebidCreative)
    }

    /// nexx360's line items render Prebid creatives without dispatching the app event.
    func testWithoutTheAppEventTheCreativesPrebidMarkupStillResizes() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 57)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        probes.removeAll()
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(probes.count, 1, "probed once, after the load")
        XCTAssertEqual(reportedHeights(), [], "no 300x600 bounce before the answer")

        probes[0](CGSize(width: 300, height: 250))
        XCTAssertEqual(reportedHeights(), [250])
    }

    func testAProbeThatNeverAnswersFallsBackToGamSize() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 59)
        defer { ad.dispose() }
        ad.probeTimeout = 0.05
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        probes.removeAll()
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(reportedHeights(), [])

        let settled = expectation(description: "timeout")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(reportedHeights(), [600])
        probes.first?(CGSize(width: 300, height: 250)) // too late: settled
        XCTAssertEqual(reportedHeights(), [600])
    }

    func testALateProbeAnswerCannotResizeTheNextLoad() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 58)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        let request = try XCTUnwrap(native.onLoadRequest)
        let size = try XCTUnwrap(native.onAdSizeChanged)
        probes.removeAll()
        request(AdManagerRequest())
        size(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        let stale = try XCTUnwrap(probes.first)
        request(AdManagerRequest()) // refresh
        messenger.calls.removeAll()
        stale(CGSize(width: 300, height: 250))
        XCTAssertEqual(reportedHeights(), [])
    }

    func testEarlyPrebidEventDoesNotCutThePreviousCreative() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 54)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        let request = try XCTUnwrap(native.onLoadRequest)
        let size = try XCTUnwrap(native.onAdSizeChanged)
        request(AdManagerRequest())
        size(CGSize(width: 300, height: 600)) // GAM's own creative, no Prebid event
        ad.bannerViewDidReceiveAd(google)
        messenger.calls.removeAll()

        request(AdManagerRequest()) // refresh; the old 300x600 is still on screen
        ad.adView(google, didReceiveAppEvent: "Prebid", with: nil)
        XCTAssertEqual(reportedHeights(), [], "the previous creative must not be cut")
        size(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(reportedHeights(), [250])
    }

    // MARK: onAdRendered — once per load, after onAdLoaded, with the size that load shows

    /// The ad events Dart received, in order: `onAdRendered` / `onAdSizeChanged` with their height.
    private func adEvents() -> [String] {
        messenger.calls.compactMap { call in
            guard let args = call.arguments as? [String: Any],
                  let name = args["eventName"] as? String,
                  ["onAdLoaded", "onAdSizeChanged", "onAdRendered"].contains(name) else { return nil }
            if name == "onAdLoaded" { return name }
            return "\(name) \(args["width"] as? Int ?? 0)x\(args["height"] as? Int ?? 0)"
        }
    }

    func testRenderedFollowsLoadedOncePerLoadWithThatLoadsSize() throws {
        let ad = prebidResizeBanner(enabled: false, adId: 80)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(adEvents(), ["onAdSizeChanged 300x600", "onAdLoaded", "onAdRendered 300x600"])

        // A refresh at the same size: no size change, but a new delivery.
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600)) // a repeat callback
        XCTAssertEqual(adEvents(), ["onAdLoaded", "onAdRendered 300x600"])
    }

    func testRenderedWaitsForTheProbeAndCarriesThePrebidSize() throws {
        let ad = prebidResizeBanner(enabled: true, adId: 81)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        let google = AdManagerBannerView(adSize: adSizeFor(cgSize: CGSize(width: 300, height: 600)))
        probes.removeAll()
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 300, height: 600))
        ad.bannerViewDidReceiveAd(google)
        XCTAssertEqual(adEvents(), ["onAdLoaded"], "held while the probe decides")
        probes[0](CGSize(width: 300, height: 250))
        XCTAssertEqual(adEvents(), ["onAdLoaded", "onAdSizeChanged 300x250", "onAdRendered 300x250"])
    }

    func testAFluidRefreshRendersOnlyOnceItsOwnHeightArrives() throws {
        let (ad, google) = fluidBanner(includeFluid: true, adId: 82)
        defer { ad.dispose() }
        let native = try XCTUnwrap(ad.auBannerView)
        native.frame = CGRect(x: 0, y: 0, width: 390, height: 250)
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        let view = try XCTUnwrap(google())
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 390, height: 410))
        ad.bannerViewDidReceiveAd(view)

        // The refresh: Google's load completes before the fluid creative reports its height.
        messenger.calls.removeAll()
        try XCTUnwrap(native.onLoadRequest)(AdManagerRequest())
        ad.bannerViewDidReceiveAd(view)
        XCTAssertEqual(adEvents(), ["onAdLoaded"], "not the previous creative's 410")
        try XCTUnwrap(native.onAdSizeChanged)(CGSize(width: 390, height: 300))
        XCTAssertEqual(adEvents(), ["onAdLoaded", "onAdSizeChanged 390x300", "onAdRendered 390x300"])
    }

    func testPublisherAndInterstitialPausesCannotClearEachOther() throws {
        let realBanner = FBannerAd(adUnitId: "/test", auConfigId: "test",
            sizes: [FAdSize(width: 300, height: 250)], isAdaptiveSize: false, isLazyLoad: true,
            smartRefresh: false, prefetchMarginPoints: 0, refreshTimeInterval: nil,
            adFormat: .banner, apiParameters: [], videoProtocols: [], videoPlacement: .InBanner,
            videoPlaybackMethods: [], videoBitrate: FVideoBitrate(min: 0, max: 0),
            videoDuration: FVideoDuration(min: 0, max: 0), pbAdSlot: nil, gpId: nil,
            customImpOrtbConfig: nil, pageKey: "route-1", rootViewController: UIViewController(),
            adId: 4, manager: manager)
        // A real SDK configuration without network requests. Inspect its own state, not a test
        // mirror of the two booleans in FBannerAd; missing reflection fields fail loudly.
        realBanner.auBannerView = AUBannerView(configId: "test", adSize: CGSize(width: 300, height: 250), adFormats: [.banner])
        defer { realBanner.dispose() }
        realBanner.auBannerView!.adUnitConfiguration.setAutoRefreshMillis(time: 30_000)
        func refreshing() throws -> Bool {
            let configuration = realBanner.auBannerView!.adUnitConfiguration!
            let model = try XCTUnwrap(Mirror(reflecting: configuration).children.first { $0.label == "autorefreshEventModel" }?.value)
            return try XCTUnwrap(Mirror(reflecting: model).children.first { $0.label == "isAutorefresh" }?.value as? Bool)
        }
        XCTAssertTrue(try refreshing())
        realBanner.setFullScreenCovered(true)
        realBanner.resumeAutoRefresh()
        XCTAssertFalse(try refreshing(), "Publisher resume must not clear the interstitial cover")
        realBanner.pauseAutoRefresh()
        realBanner.setFullScreenCovered(false)
        XCTAssertFalse(try refreshing(), "Interstitial dismissal must not clear a publisher pause")
        realBanner.resumeAutoRefresh()
        XCTAssertTrue(try refreshing())
    }
}
