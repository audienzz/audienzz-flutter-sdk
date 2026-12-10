import AudienzziOSSDK
import Flutter
import GoogleMobileAds
import UIKit

/// The anchors Dart's `AudienzzAnchorBanner` widgets asked for. Each one is a native
/// `AUAnchoredBannerView` docked to the top view controller, whose safe area grows by its height
/// (Flutter's `MediaQuery.padding`). Dart fetches the ad configs itself, so the one an anchor needs
/// is handed to the native SDK first (`AudienzzRemoteConfig.registerAdConfigs`).
///
/// Flutter calls the plugin on the main thread, hence `MainActor.assumeIsolated` around the
/// anchor's main-actor methods.
final class FAnchorManager {
    private let channel: FlutterMethodChannel
    private var anchors: [Int: (view: AUAnchoredBannerView, events: Events)] = [:]

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    /// - Returns: false when the arguments lack an anchor id or ad config id, or there is no host.
    func attach(_ args: [String: Any], host: UIViewController?) -> Bool {
        guard let id = (args["anchorId"] as? NSNumber)?.intValue,
              let adConfigId = args["adConfigId"] as? String,
              let host = host.map(Self.top(of:)) else { return false }
        if let json = args["adConfig"] as? String {
            AudienzzRemoteConfig.shared.registerAdConfigs(json: Data(json.utf8))
        }
        detach(id)

        let view = AUAnchoredBannerView(adConfigId: adConfigId)
        // Only what the app set: an unset value is left to the backend anchorConfig.
        switch args["position"] as? String {
        case "top": view.position = .top
        case "bottom": view.position = .bottom
        default: break
        }
        switch args["control"] as? String {
        case "none": view.controlStyle = .none
        case "collapse": view.controlStyle = .collapse
        case "close": view.controlStyle = .close
        default: break
        }
        if let collapsible = args["collapsible"] as? Bool { view.collapsible = collapsible }
        if let max = args["collapsibleMaxPerSession"] as? Int {
            view.collapsibleMaxPerSession = Swift.max(0, max)
        }
        if let interval = args["collapsibleMinIntervalSeconds"] as? Int {
            view.collapsibleMinIntervalSeconds = Swift.max(0, interval)
        }
        if let raw = (args["closeDuration"] as? String)?.uppercased() {
            if raw == "SESSION" {
                view.closeDuration = .session
            } else if raw == "PAGE" {
                view.closeDuration = .page
            } else if let seconds = AUAnchoredBannerView.parseDuration(raw) {
                view.closeDuration = .timed
                view.closeDurationSeconds = seconds
            }
        }
        // Flutter sends 0 when Dart drives the scroll trigger (native cannot see Flutter's scrolling).
        if let points = (args["showAfterScrollPoints"] as? NSNumber)?.doubleValue {
            view.showAfterScrollPoints = CGFloat(Swift.max(0, points))
        }
        if let seconds = (args["showAfterSeconds"] as? NSNumber)?.doubleValue {
            view.showAfterSeconds = Swift.max(0, seconds)
        }
        view.appearance = Self.appearance(args["colors"] as? [String: Any])

        let events = Events(id: id, channel: channel)
        view.delegate = events
        view.banner.onAdSizeChanged = { [weak events] size in
            guard size.width > 0, size.height > 0 else { return }
            events?.emit("onAdSizeChanged", ["width": size.width, "height": size.height])
        }
        view.onCollapseChanged = { [weak events] in events?.emit("onCollapseChanged", ["collapsed": $0]) }
        view.onClose = { [weak events] in events?.emit("onClose") }
        // Must precede attach, which is where the ad joins the page.
        if let pageKey = args["pageKey"] as? String { view.banner.setScreen(pageKey) }
        // Before attach, so the first auction already carries them.
        FSlotTargeting.apply(FSlotTargeting.read(args["slotTargeting"]), to: view.banner)

        anchors[id] = (view, events)
        MainActor.assumeIsolated { view.attach(to: host) }
        return true
    }

    func detach(_ id: Int) {
        guard let anchor = anchors.removeValue(forKey: id) else { return }
        anchor.view.delegate = nil
        anchor.view.onCollapseChanged = nil
        anchor.view.onClose = nil
        MainActor.assumeIsolated { anchor.view.detach() }
    }

    func setCollapsed(_ id: Int, collapsed: Bool) {
        guard let view = anchors[id]?.view else { return }
        MainActor.assumeIsolated { view.setCollapsed(collapsed, animated: true) }
    }

    /// Replaces the anchor's slot key-values; applies from its next auction, no re-dock.
    func setSlotTargeting(_ id: Int, _ raw: Any?) {
        guard let view = anchors[id]?.view else { return }
        FSlotTargeting.apply(FSlotTargeting.read(raw), to: view.banner, clearing: true)
    }

    func disposeAll() {
        anchors.keys.forEach { detach($0) }
    }

    /// The root view controller, or what it presents (a modal route's host).
    private static func top(of root: UIViewController) -> UIViewController {
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private static func appearance(_ colors: [String: Any]?) -> AUAnchoredBannerView.Appearance {
        let appearance = AUAnchoredBannerView.Appearance()
        func color(_ key: String) -> UIColor? {
            guard let pair = colors?[key] as? [String: Any] else { return nil }
            return AUAnchoredBannerView.Appearance.dynamic(light: pair["light"] as? String,
                                                           dark: pair["dark"] as? String)
        }
        appearance.backgroundColor = color("background")
        appearance.hairlineColor = color("hairline")
        appearance.tabBackgroundColor = color("tab")
        appearance.tabIconColor = color("icon")
        return appearance
    }

    /// Google callbacks of one anchor, sent to Dart as `onAnchorEvent`.
    final class Events: NSObject, GoogleMobileAds.BannerViewDelegate {
        private let id: Int
        private let channel: FlutterMethodChannel

        init(id: Int, channel: FlutterMethodChannel) {
            self.id = id
            self.channel = channel
        }

        func emit(_ event: String, _ extra: [String: Any] = [:]) {
            var args: [String: Any] = ["anchorId": id, "eventName": event]
            extra.forEach { args[$0.key] = $0.value }
            channel.invokeMethod("onAnchorEvent", arguments: args)
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            emit("onAdLoaded", ["width": bannerView.adSize.size.width, "height": bannerView.adSize.size.height])
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            emit("onAdFailedToLoad", ["code": (error as NSError).code, "message": error.localizedDescription])
        }

        func bannerViewDidRecordClick(_ bannerView: BannerView) { emit("onAdClicked") }
        func bannerViewDidRecordImpression(_ bannerView: BannerView) { emit("onAdImpression") }
        func bannerViewWillPresentScreen(_ bannerView: BannerView) { emit("onAdOpened") }
        func bannerViewDidDismissScreen(_ bannerView: BannerView) { emit("onAdClosed") }
    }
}
