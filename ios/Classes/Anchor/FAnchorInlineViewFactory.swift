import Flutter
import UIKit

/// The platform view of an inline `AudienzzAnchorBanner`: an empty container the anchor of the
/// same id (`creationParams`) is attached into, once both exist.
final class FAnchorInlineViewFactory: NSObject, FlutterPlatformViewFactory {
    private let manager: FAnchorManager

    init(manager: FAnchorManager) {
        self.manager = manager
        super.init()
    }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> any FlutterPlatformView {
        let container = UIView(frame: frame)
        // The anchor reports its height before Dart resizes the view: never draw outside it.
        container.clipsToBounds = true
        if let id = (args as? NSNumber)?.intValue {
            manager.registerInlineContainer(container, for: id)
        }
        return FAnchorInlineView(container)
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }
}

private final class FAnchorInlineView: NSObject, FlutterPlatformView {
    private let container: UIView

    init(_ container: UIView) {
        self.container = container
    }

    func view() -> UIView { container }
}
