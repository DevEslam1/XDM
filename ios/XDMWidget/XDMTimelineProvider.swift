import WidgetKit
import Foundation

struct XDMTimelineProvider: TimelineProvider {

    func placeholder(in context: Context) -> XDMWidgetEntry {
        XDMWidgetEntry(
            date: Date(),
            tasks: [
                WidgetTaskSummaryItem(
                    id: "sample_1",
                    fileName: "ubuntu-24.04-desktop-amd64.iso",
                    status: "downloading",
                    progress: 0.65,
                    speedBytesPerSec: 5_242_880,
                    etaSeconds: 180,
                    fileSizeBytes: 2_500_000_000,
                    downloadedBytes: 1_625_000_000,
                    category: "Video",
                    isTorrent: false,
                    isAppUpdate: false
                ),
                WidgetTaskSummaryItem(
                    id: "sample_2",
                    fileName: "album_master_2026.zip",
                    status: "downloading",
                    progress: 0.30,
                    speedBytesPerSec: 2_097_152,
                    etaSeconds: 420,
                    fileSizeBytes: 800_000_000,
                    downloadedBytes: 240_000_000,
                    category: "Archive",
                    isTorrent: true,
                    isAppUpdate: false
                )
            ],
            totalActiveCount: 2,
            totalSpeedBytesPerSec: 7_340_032,
            completedTodayCount: 8,
            failedCount: 0,
            availableStorageBytes: 12_800_000_000,
            isOnWifi: true,
            selectedTab: "downloading"
        )
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (XDMWidgetEntry) -> Void
    ) {
        let entry = XDMWidgetDataLoader.loadStats() ?? placeholder(in: context)
        completion(entry)
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<XDMWidgetEntry>) -> Void
    ) {
        let entry = XDMWidgetDataLoader.loadStats() ?? placeholder(in: context)

        // Realistic 15-minute refresh policy aligned with iOS WidgetKit budget.
        // Live updates are pushed by the app via throttled reloadAllTimelines().
        let refreshInterval: TimeInterval = 900
        let timeline = Timeline(
            entries: [entry],
            policy: .after(Date().addingTimeInterval(refreshInterval))
        )
        completion(timeline)
    }
}
