import Foundation
import WidgetKit

/// Service for writing shared download metrics to App Group shared container for iOS Widget consumption.
public class XDMWidgetDataStore: NSObject {
    public static let shared = XDMWidgetDataStore()
    public static let appGroupID = "group.com.dmx.app"
    public static let activeDownloadsCountKey = "xdm_active_downloads_count"
    public static let pauseAllKey = "xdm_pause_all"
    public static let resumeAllKey = "xdm_resume_all"

    private let appGroupID = XDMWidgetDataStore.appGroupID
    private let statsFileName = "xdm_widget_stats.json"
    private let minReloadInterval: TimeInterval = 15.0
    private let reloadLock = NSLock()
    private var lastReloadTime: Date = .distantPast

    /// Saves the complete JSON dashboard payload pushed by the Flutter engine
    /// to the App Group shared container and reloads WidgetKit timelines (throttled).
    public func saveDashboardJson(_ jsonString: String) {
        guard let data = jsonString.data(using: .utf8),
              let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        else { return }

        let fileURL = containerURL.appendingPathComponent(statsFileName)
        try? data.write(to: fileURL, options: .atomic)

        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let defaults = UserDefaults(suiteName: appGroupID) {
            if let activeCount = (json["totalActiveCount"] as? Int) ?? (json["activeCount"] as? Int) {
                defaults.set(activeCount, forKey: XDMWidgetDataStore.activeDownloadsCountKey)
                defaults.set(activeCount, forKey: "xdm_active_count")
            }
            if let speed = (json["totalSpeedBytesPerSec"] as? NSNumber)?.int64Value {
                defaults.set(speed, forKey: "xdm_speed")
            }
            if let completed = (json["completedTodayCount"] as? Int) ?? (json["completedCount"] as? Int) {
                defaults.set(completed, forKey: "xdm_completed_count")
            }
        }

        reloadTimelinesIfNeeded(force: false)
    }

    /// Legacy overload for backward compatibility.
    public func updateWidgetData(
        activeCount: Int,
        speedBytesPerSec: Int64,
        completedCount: Int,
        progress: Double = 0.0,
        topFileName: String = ""
    ) {
        let clampedProgress = min(max(progress, 0.0), 1.0)
        let dict: [String: Any] = [
            "totalActiveCount": activeCount,
            "totalSpeedBytesPerSec": speedBytesPerSec,
            "completedTodayCount": completedCount,
            "activeCount": activeCount,
            "topFileName": topFileName,
            "tasks": [
                [
                    "id": "top_task",
                    "fileName": topFileName,
                    "status": activeCount > 0 ? "downloading" : "completed",
                    "progress": clampedProgress,
                    "speedBytesPerSec": speedBytesPerSec,
                    "fileSizeBytes": Int64(0),
                    "downloadedBytes": Int64(0),
                    "category": "File",
                    "isTorrent": false,
                    "isAppUpdate": false
                ]
            ],
            "updatedAt": Date().timeIntervalSince1970
        ]

        if let defaults = UserDefaults(suiteName: appGroupID) {
            defaults.set(activeCount, forKey: XDMWidgetDataStore.activeDownloadsCountKey)
            defaults.set(activeCount, forKey: "xdm_active_count")
            defaults.set(speedBytesPerSec, forKey: "xdm_speed")
            defaults.set(completedCount, forKey: "xdm_completed_count")
        }

        if let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
           let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            let fileURL = containerURL.appendingPathComponent(statsFileName)
            try? data.write(to: fileURL, options: .atomic)
        }

        reloadTimelinesIfNeeded(force: false)
    }

    /// Coalesces/throttles WidgetCenter timeline reloads to preserve iOS reload budget.
    public func reloadTimelinesIfNeeded(force: Bool = false) {
        reloadLock.lock()
        let now = Date()
        let shouldReload = force || now.timeIntervalSince(lastReloadTime) >= minReloadInterval
        if shouldReload {
            lastReloadTime = now
        }
        reloadLock.unlock()

        guard shouldReload else { return }
        if #available(iOS 14.0, *) {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    public func getFreeDiskSpace() -> Int64 {
        // FIX(A-2): Query the App Group container volume first, fallback to NSHomeDirectory()
        let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        let fileURL = containerURL ?? URL(fileURLWithPath: NSHomeDirectory())
        do {
            let values = try fileURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage {
                return capacity
            }
        } catch {
            print("Failed to fetch free disk space: \(error)")
        }
        return -1
    }
}

