import PaceLeftKit
import BackgroundTasks
import Foundation
import WidgetKit

/// BGAppRefreshTask: read iCloud → history → cache → widget reload → schedule the next one.
/// iOS decides if and when this runs; nothing in the UI promises an interval.
enum BackgroundRefresh {
    /// Must match BGTaskSchedulerPermittedIdentifiers ($(PACELEFT_BUNDLE_ID).refresh).
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "com.example.paceleft") + ".refresh" }
    static let earliestDelay: TimeInterval = 30 * 60

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(earliestDelay)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Unavailable in the simulator or when Background App Refresh is off; the app still works.
        }
    }

    static func reloadWidgets() {
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetContent.overviewKind)
    }
}
