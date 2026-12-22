import Flutter
import UIKit
import UserNotifications
import BackgroundTasks
#if canImport(ActivityKit)
import ActivityKit
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self
      registerNotificationCategories()
    }

    // Register background task handlers BEFORE the Flutter engine is set up
    // so a background launch always has its handlers in place.
    if #available(iOS 13.0, *) {
      BGTaskScheduler.shared.register(
        forTaskWithIdentifier: "com.dmx.app.download",
        using: nil
      ) { task in
        // A2: Safe cast — guard against iOS delivering an unexpected BGTask subclass.
        guard let processingTask = task as? BGProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        IosBackgroundDownloadHandler.shared.handleDownloadTask(task: processingTask)
      }

      BGTaskScheduler.shared.register(
        forTaskWithIdentifier: "com.dmx.app.torrent.refresh",
        using: nil
      ) { task in
        // A2: Safe cast — guard against iOS delivering an unexpected BGTask subclass.
        guard let processingTask = task as? BGProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        XDMTorrentBackgroundManager.shared.handleTorrentRefreshTask(task: processingTask)
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if #available(iOS 13.0, *) {
      IosBackgroundDownloadHandler.register(with: engineBridge.pluginRegistry.registrar(forPlugin: "IosBackgroundDownloadHandler")!)

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMWidgetBridge")?.messenger() {
        let widgetBridgeChannel = FlutterMethodChannel(
          name: "com.dmx.app/widget_bridge",
          binaryMessenger: messenger
        )
        widgetBridgeChannel.setMethodCallHandler { call, result in
          switch call.method {
          case "pushDashboard":
            guard let json = call.arguments as? String else {
              result(false)
              return
            }
            XDMWidgetDataStore.shared.saveDashboardJson(json)
            result(true)
          case "getFreeDiskSpace":
            let space = XDMWidgetDataStore.shared.getFreeDiskSpace()
            result(space)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMTorrentBackground")?.messenger() {
        let torrentBgChannel = FlutterMethodChannel(
          name: "com.dmx.app/torrent_background",
          binaryMessenger: messenger
        )

        XDMTorrentBackgroundManager.shared.onTorrentsPaused = { [weak torrentBgChannel] in
          DispatchQueue.main.async {
            torrentBgChannel?.invokeMethod("onTorrentsPaused", arguments: nil)
          }
        }
        XDMTorrentBackgroundManager.shared.onTorrentsResumed = { [weak torrentBgChannel] in
          DispatchQueue.main.async {
            torrentBgChannel?.invokeMethod("onTorrentsResumed", arguments: nil)
          }
        }

        torrentBgChannel.setMethodCallHandler { call, result in
          switch call.method {
          case "saveTorrentResumeData":
            guard let args = call.arguments as? [String: Any],
                  let data = args["data"] as? FlutterStandardTypedData else {
              result(false)
              return
            }
            if let infoHash = args["infoHash"] as? String, !infoHash.isEmpty {
              XDMTorrentBackgroundManager.shared.saveTorrentResumeData(
                infoHash: infoHash,
                data: data.data
              )
              result(true)
            } else if let torrentId = args["torrentId"] as? Int {
              XDMTorrentBackgroundManager.shared.saveTorrentResumeData(
                torrentId: torrentId,
                data: data.data
              )
              result(true)
            } else {
              result(false)
            }

          case "loadTorrentResumeData":
            guard let args = call.arguments as? [String: Any] else {
              result(nil)
              return
            }
            let data: Data?
            if let infoHash = args["infoHash"] as? String, !infoHash.isEmpty {
              data = XDMTorrentBackgroundManager.shared.loadTorrentResumeData(
                infoHash: infoHash
              )
            } else if let torrentId = args["torrentId"] as? Int {
              data = XDMTorrentBackgroundManager.shared.loadTorrentResumeData(
                torrentId: torrentId
              )
            } else {
              data = nil
            }
            result(data != nil ? FlutterStandardTypedData(bytes: data!) : nil)

          case "clearTorrentResumeData":
            guard let args = call.arguments as? [String: Any] else {
              result(false)
              return
            }
            if let infoHash = args["infoHash"] as? String, !infoHash.isEmpty {
              XDMTorrentBackgroundManager.shared.clearTorrentResumeData(infoHash: infoHash)
              result(true)
            } else if let torrentId = args["torrentId"] as? Int {
              XDMTorrentBackgroundManager.shared.clearTorrentResumeData(torrentId: torrentId)
              result(true)
            } else {
              result(false)
            }

          case "setActiveTorrentIds":
            guard let args = call.arguments as? [String: Any],
                  let ids = args["ids"] as? [Int] else {
              result(false)
              return
            }
            XDMTorrentBackgroundManager.shared.setActiveTorrentIds(ids)
            result(true)

          case "appDidEnterBackground":
            XDMTorrentBackgroundManager.shared.appDidEnterBackground(
              activeTorrentIds: XDMTorrentBackgroundManager.shared.getActiveTorrentIds()
            )
            result(true)

          case "appWillEnterForeground":
            XDMTorrentBackgroundManager.shared.appWillEnterForeground()
            result(true)

          case "getActiveTorrentIds":
            let ids = XDMTorrentBackgroundManager.shared.getActiveTorrentIds()
            result(ids)

          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMThermalChannel")?.messenger() {
        let thermalChannel = FlutterMethodChannel(
          name: "com.dmx.app/thermal",
          binaryMessenger: messenger
        )
        thermalChannel.setMethodCallHandler { call, result in
          switch call.method {
          case "getThermalStatus":
            result(ProcessInfo.processInfo.thermalState.rawValue)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMPowerChannel")?.messenger() {
        let powerChannel = FlutterMethodChannel(
          name: "com.dmx.app/power",
          binaryMessenger: messenger
        )
        UIDevice.current.isBatteryMonitoringEnabled = true
        powerChannel.setMethodCallHandler { call, result in
          switch call.method {
          case "isLowPowerModeEnabled", "isLowPowerMode":
            result(ProcessInfo.processInfo.isLowPowerModeEnabled)
          case "getBatteryLevel":
            result(UIDevice.current.batteryLevel)
          case "getBatteryState":
            let state: String
            switch UIDevice.current.batteryState {
            case .charging: state = "charging"
            case .full: state = "full"
            case .unplugged: state = "unplugged"
            default: state = "unknown"
            }
            result(state)
          case "isScreenOn":
            result(UIApplication.shared.applicationState == .active)
          case "getPowerInfo":
            let state: String
            switch UIDevice.current.batteryState {
            case .charging: state = "charging"
            case .full: state = "full"
            case .unplugged: state = "unplugged"
            default: state = "unknown"
            }
            result([
              "isLowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
              "batteryLevel": UIDevice.current.batteryLevel,
              "batteryState": state
            ])
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMDeviceChannel")?.messenger() {
        let deviceChannel = FlutterMethodChannel(
          name: "com.dmx.app/device",
          binaryMessenger: messenger
        )
        deviceChannel.setMethodCallHandler { call, result in
          let totalBytes = Int64(ProcessInfo.processInfo.physicalMemory)
          let totalRamMb = totalBytes / (1024 * 1024)
          switch call.method {
          case "getTotalMemoryBytes":
            result(totalBytes)
          case "getDeviceInfo":
            result([
              "totalRamMb": totalRamMb,
              "totalMemoryBytes": totalBytes
            ])
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMSpotlightChannel")?.messenger() {
        let spotlightChannel = FlutterMethodChannel(
          name: "com.dmx.app/spotlight",
          binaryMessenger: messenger
        )
        spotlightChannel.setMethodCallHandler { call, result in
          guard let args = call.arguments as? [String: Any] else {
            result(FlutterMethodNotImplemented)
            return
          }
          switch call.method {
          case "indexDownloadedFile":
            guard let taskId = args["taskId"] as? String,
                  let title = args["title"] as? String,
                  let filePath = args["filePath"] as? String else {
              result(false)
              return
            }
            let mimeType = args["mimeType"] as? String
            XDMSpotlightService.shared.indexDownloadedFile(
              taskId: taskId,
              title: title,
              filePath: filePath,
              mimeType: mimeType
            )
            result(true)
          case "deindexFile":
            guard let taskId = args["taskId"] as? String else {
              result(false)
              return
            }
            XDMSpotlightService.shared.deindexFile(taskId: taskId)
            result(true)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMWidgetDataChannel")?.messenger() {
        let widgetDataChannel = FlutterMethodChannel(
          name: "com.dmx.app/widget_data",
          binaryMessenger: messenger
        )
        widgetDataChannel.setMethodCallHandler { call, result in
          switch call.method {
          case "updateWidgetData":
            guard let args = call.arguments as? [String: Any] else {
              result(false)
              return
            }
            let activeCount = (args["activeCount"] as? Int) ?? 0
            let speedBytesPerSec = (args["speedBytesPerSec"] as? NSNumber)?.int64Value ?? 0
            let completedCount = (args["completedCount"] as? Int) ?? 0
            let progress = (args["progress"] as? Double) ?? 0.0
            let topFileName = (args["topFileName"] as? String) ?? ""
            XDMWidgetDataStore.shared.updateWidgetData(
              activeCount: activeCount,
              speedBytesPerSec: speedBytesPerSec,
              completedCount: completedCount,
              progress: progress,
              topFileName: topFileName
            )
            result(true)
          case "reloadWidget":
            XDMWidgetDataStore.shared.reloadTimelinesIfNeeded(force: true)
            result(true)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      }

      if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "XDMLiveActivityChannel")?.messenger() {
        let liveActivityChannel = FlutterMethodChannel(
          name: "com.dmx.app/live_activity",
          binaryMessenger: messenger
        )
        liveActivityChannel.setMethodCallHandler { call, result in
          #if canImport(ActivityKit)
          if #available(iOS 16.1, *) {
            switch call.method {
            case "isSupported":
              result(["areActivitiesEnabled": ActivityAuthorizationInfo().areActivitiesEnabled])
            case "startActivity":
              guard let args = call.arguments as? [String: Any],
                    let taskId = args["taskId"] as? String,
                    let fileName = args["fileName"] as? String else {
                result(false)
                return
              }
              let attributes = XDMDownloadAttributes(taskId: taskId, fileName: fileName)
              let contentState = XDMDownloadAttributes.ContentState(
                fileName: fileName,
                progress: 0.0,
                speedBytesPerSec: 0,
                etaSeconds: 0,
                downloadedBytes: 0,
                totalBytes: 0
              )
              do {
                _ = try Activity.request(attributes: attributes, contentState: contentState, pushType: nil)
                result(true)
              } catch {
                result(false)
              }
            case "updateActivity":
              guard let args = call.arguments as? [String: Any],
                    let taskId = args["taskId"] as? String else {
                result(false)
                return
              }
              let progress = min(max((args["progress"] as? Double) ?? 0.0, 0.0), 1.0)
              let speed = (args["speed"] as? NSNumber)?.int64Value ?? 0
              let eta = (args["eta"] as? Int) ?? 0
              let downloadedBytes = (args["downloadedBytes"] as? NSNumber)?.int64Value
              let totalBytes = (args["totalBytes"] as? NSNumber)?.int64Value
              if let activity = Activity<XDMDownloadAttributes>.activities.first(where: { $0.attributes.taskId == taskId }) {
                let state = XDMDownloadAttributes.ContentState(
                  fileName: activity.attributes.fileName,
                  progress: progress,
                  speedBytesPerSec: speed,
                  etaSeconds: eta,
                  downloadedBytes: downloadedBytes,
                  totalBytes: totalBytes
                )
                Task {
                  await activity.update(using: state)
                }
              }
              result(true)
            case "endActivity":
              guard let args = call.arguments as? [String: Any],
                    let taskId = args["taskId"] as? String else {
                result(false)
                return
              }
              if let activity = Activity<XDMDownloadAttributes>.activities.first(where: { $0.attributes.taskId == taskId }) {
                Task {
                  await activity.end(dismissalPolicy: .after(.now + 30))
                }
              }
              result(true)
            case "endAllActivities":
              for activity in Activity<XDMDownloadAttributes>.activities {
                Task {
                  await activity.end(dismissalPolicy: .immediate)
                }
              }
              result(true)
            default:
              result(FlutterMethodNotImplemented)
            }
          } else {
            result(call.method == "isSupported" ? ["areActivitiesEnabled": false] : false)
          }
          #else
          result(call.method == "isSupported" ? ["areActivitiesEnabled": false] : false)
          #endif
        }
      }
    }
  }

  override func applicationDidEnterBackground(_ application: UIApplication) {
    if #available(iOS 13.0, *) {
      // Keep active downloads moving: schedule the download processing task
      // so iOS wakes us when network conditions allow.
      if XDMBackgroundDownloadManager.shared.hasActiveDownloads() {
        IosBackgroundDownloadHandler.shared.scheduleBackgroundProcessing()
      }
      let activeIds = XDMTorrentBackgroundManager.shared.getActiveTorrentIds()
      XDMTorrentBackgroundManager.shared.appDidEnterBackground(activeTorrentIds: activeIds)
    }
    super.applicationDidEnterBackground(application)
  }

  override func applicationWillEnterForeground(_ application: UIApplication) {
    if #available(iOS 13.0, *) {
      XDMTorrentBackgroundManager.shared.appWillEnterForeground()
    }
    super.applicationWillEnterForeground(application)
  }

  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if #available(iOS 13.0, *) {
      XDMBackgroundDownloadManager.shared.backgroundCompletionHandler = completionHandler
    } else {
      completionHandler()
    }
  }

  private func registerNotificationCategories() {
    if #available(iOS 10.0, *) {
      let pauseAction = UNNotificationAction(
        identifier: "XDM_ACTION_PAUSE",
        title: "Pause",
        options: []
      )
      let resumeAction = UNNotificationAction(
        identifier: "XDM_ACTION_RESUME",
        title: "Resume",
        options: []
      )
      let cancelAction = UNNotificationAction(
        identifier: "XDM_ACTION_CANCEL",
        title: "Cancel",
        options: [.destructive]
      )

      let category = UNNotificationCategory(
        identifier: "XDM_DOWNLOAD_CATEGORY",
        actions: [pauseAction, resumeAction, cancelAction],
        intentIdentifiers: [],
        options: [.customDismissAction]
      )

      UNUserNotificationCenter.current().setNotificationCategories([category])
    }
  }

  @available(iOS 10.0, *)
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let userInfo = response.notification.request.content.userInfo
    if let taskId = userInfo["taskId"] as? String {
      let actionId = response.actionIdentifier
      if #available(iOS 13.0, *) {
        switch actionId {
        case "XDM_ACTION_PAUSE":
          XDMBackgroundDownloadManager.shared.pauseDownload(taskId: taskId)
        case "XDM_ACTION_RESUME":
          if let urlStr = userInfo["url"] as? String, let path = userInfo["destinationPath"] as? String {
            XDMBackgroundDownloadManager.shared.resumeDownload(taskId: taskId, urlStr: urlStr, destinationPath: path)
          }
        case "XDM_ACTION_CANCEL":
          XDMBackgroundDownloadManager.shared.cancelDownload(taskId: taskId)
        default:
          break
        }
      }
    }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }
}

#if canImport(ActivityKit)
@available(iOS 16.1, *)
struct XDMDownloadAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    var fileName: String
    var progress: Double
    var speedBytesPerSec: Int64
    var etaSeconds: Int
    var downloadedBytes: Int64?
    var totalBytes: Int64?
  }
  var taskId: String
  var fileName: String
}
#endif
