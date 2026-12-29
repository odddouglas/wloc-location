import Foundation
import WidgetKit

@objc(WLOCWidgetBridge)
public final class WLOCWidgetBridge: NSObject {
    @objc public static func reloadAllTimelines() {
        if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
