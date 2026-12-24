import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../features/downloads/models/download_task.dart';
import 'ios_background_service.dart';
import 'logging_service.dart';

final _log = LoggingService.logger('IosBackgroundCapability');

abstract class BackgroundDownloadService {
  Future<bool> isSupported();
  Future<void> start(DownloadTask task);
  Future<void> pause(String taskId);
  Future<void> resume(String taskId);
  Future<void> cancel(String taskId);
  Stream<Map<String, dynamic>> progressStream();
}

/// Implementation of iOS background download capability contract, aligned with
/// [IosBackgroundService] and native `IosBackgroundDownloadHandler.swift`.
class IosBackgroundCapability implements BackgroundDownloadService {
  static const EventChannel _eventChannel =
      EventChannel('com.dmx.app/background_download_events');

  static final IosBackgroundCapability instance =
      IosBackgroundCapability._internal();
  IosBackgroundCapability._internal();

  final Map<String, ({String url, String destinationPath})> _taskMeta = {};

  @override
  Future<bool> isSupported() async {
    return !kIsWeb && Platform.isIOS;
  }

  @override
  Future<void> start(DownloadTask task) async {
    if (!await isSupported()) {
      _log.warning(
        'iOS background download not supported on this platform',
      );
      return;
    }
    final taskId = task.id.toString();
    _taskMeta[taskId] = (url: task.url, destinationPath: task.savePath);
    await IosBackgroundService.startNativeDownload(
      taskId: taskId,
      url: task.url,
      destinationPath: task.savePath,
    );
  }

  @override
  Future<void> pause(String taskId) async {
    if (!await isSupported()) return;
    await IosBackgroundService.pauseNativeDownload(taskId);
  }

  @override
  Future<void> resume(String taskId) async {
    if (!await isSupported()) return;
    final meta = _taskMeta[taskId];
    await IosBackgroundService.resumeNativeDownload(
      taskId: taskId,
      url: meta?.url ?? '',
      destinationPath: meta?.destinationPath ?? '',
    );
  }

  @override
  Future<void> cancel(String taskId) async {
    _taskMeta.remove(taskId);
    if (!await isSupported()) return;
    await IosBackgroundService.cancelNativeDownload(taskId);
  }

  @override
  Stream<Map<String, dynamic>> progressStream() {
    if (kIsWeb || !Platform.isIOS) return const Stream.empty();
    try {
      return _eventChannel
          .receiveBroadcastStream()
          .map((event) => Map<String, dynamic>.from(event as Map));
    } catch (e) {
      _log.warning(
        'Error subscribing to iOS background progress stream: $e',
      );
      return const Stream.empty();
    }
  }
}
