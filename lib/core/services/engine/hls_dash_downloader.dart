import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/domain/engine_types.dart';
import 'package:dmx/core/services/engine/engine_utils.dart';
import 'package:dmx/core/services/engine/ssrf_guard.dart';
import 'package:dmx/core/services/ffmpeg_mux_service.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

// ---------------------------------------------------------------------------
// Data Models
// ---------------------------------------------------------------------------

class HlsVariant {
  const HlsVariant({
    required this.uri,
    required this.bandwidth,
    this.width,
    this.height,
    this.codecs,
    this.audioGroupId,
    this.subtitleGroupId,
  });

  final Uri uri;
  final int bandwidth;
  final int? width;
  final int? height;
  final String? codecs;
  final String? audioGroupId;
  final String? subtitleGroupId;

  int get pixelCount => (width ?? 0) * (height ?? 0);
}

class HlsAudioRendition {
  const HlsAudioRendition({
    required this.groupId,
    required this.name,
    this.language,
    this.uri,
    this.isDefault = false,
    this.autoSelect = false,
  });

  final String groupId;
  final String name;
  final String? language;
  final Uri? uri;
  final bool isDefault;
  final bool autoSelect;
}

class HlsSubtitleRendition {
  const HlsSubtitleRendition({
    required this.groupId,
    required this.name,
    this.language,
    this.uri,
    this.isDefault = false,
    this.autoSelect = false,
  });

  final String groupId;
  final String name;
  final String? language;
  final Uri? uri;
  final bool isDefault;
  final bool autoSelect;
}

class HlsMasterPlaylist {
  const HlsMasterPlaylist({
    required this.variants,
    this.audioRenditions = const [],
    this.subtitleRenditions = const [],
  });

  final List<HlsVariant> variants;
  final List<HlsAudioRendition> audioRenditions;
  final List<HlsSubtitleRendition> subtitleRenditions;

  HlsAudioRendition? resolveAudioFor(HlsVariant variant) {
    final group = variant.audioGroupId;
    if (group == null || group.isEmpty) return null;
    final candidates = audioRenditions
        .where((a) => a.groupId == group && a.uri != null)
        .toList();
    if (candidates.isEmpty) return null;
    return candidates.firstWhere(
      (a) => a.isDefault,
      orElse: () => candidates.firstWhere(
        (a) => a.autoSelect,
        orElse: () => candidates.first,
      ),
    );
  }

  List<HlsSubtitleRendition> resolveSubtitlesFor(HlsVariant variant) {
    final group = variant.subtitleGroupId;
    final candidates = subtitleRenditions.where((s) => s.uri != null);
    if (group != null && group.isNotEmpty) {
      final matched = candidates.where((s) => s.groupId == group).toList();
      if (matched.isNotEmpty) return matched;
    }
    return candidates.toList();
  }
}

class StreamVariantOption {
  const StreamVariantOption({
    required this.label,
    required this.uri,
    required this.bandwidth,
    this.width,
    this.height,
    this.codecs,
    this.audioUri,
    this.audioGroupId,
  });

  final String label;
  final Uri uri;
  final int bandwidth;
  final int? width;
  final int? height;
  final String? codecs;
  final Uri? audioUri;
  final String? audioGroupId;
}

class HlsKeyInfo {
  const HlsKeyInfo({
    required this.method,
    this.uri,
    this.ivHex,
  });

  final String method; // NONE | AES-128 | SAMPLE-AES
  final Uri? uri;
  final String? ivHex;

  bool get isAes128 => method.toUpperCase() == 'AES-128' && uri != null;
}

class HlsSegment {
  const HlsSegment({
    required this.uri,
    required this.sequenceNumber,
    this.durationSeconds = 0.0,
    this.key,
    this.initUri,
    this.initByteRangeStart,
    this.initByteRangeEnd,
    this.byteRangeStart,
    this.byteRangeEnd,
  });

  final Uri uri;
  final int sequenceNumber;
  final double durationSeconds;
  final HlsKeyInfo? key;
  final Uri? initUri;
  final int? initByteRangeStart;
  final int? initByteRangeEnd;
  final int? byteRangeStart;
  final int? byteRangeEnd;
}

class HlsMediaPlaylist {
  const HlsMediaPlaylist({
    required this.segments,
    this.initSegmentUri,
    this.initByteRangeStart,
    this.initByteRangeEnd,
    this.targetDurationSeconds = 0.0,
    this.totalDurationSeconds = 0.0,
    this.isEndList = true,
  });

  final List<HlsSegment> segments;
  final Uri? initSegmentUri;
  final int? initByteRangeStart;
  final int? initByteRangeEnd;
  final double targetDurationSeconds;
  final double totalDurationSeconds;
  final bool isEndList;
}

class DashRepresentation {
  const DashRepresentation({
    required this.id,
    required this.mimeType,
    required this.bandwidth,
    required this.segmentUris,
    this.initUri,
    this.width,
    this.height,
    this.codecs,
  });

  final String id;
  final String mimeType;
  final int bandwidth;
  final List<Uri> segmentUris;
  final Uri? initUri;
  final int? width;
  final int? height;
  final String? codecs;

  bool get isVideo =>
      mimeType.startsWith('video/') ||
      (width != null && width! > 0) ||
      (height != null && height! > 0);
  bool get isAudio => mimeType.startsWith('audio/');
}

class DashManifest {
  const DashManifest({
    this.video,
    this.audio,
    this.duration,
  });

  final DashRepresentation? video;
  final DashRepresentation? audio;
  final Duration? duration;
}

// ---------------------------------------------------------------------------
// Downloader
// ---------------------------------------------------------------------------

class HlsDashDownloader {
  HlsDashDownloader({
    Dio? dio,
    this.concurrency = 4,
    this.maxSegmentRetries = 3,
    this.enableFfmpegRemux = true,
  }) : _injectedDio = dio;

  static final _log = Logger('HlsDashDownloader');

  final Dio? _injectedDio;
  final int concurrency;
  final int maxSegmentRetries;
  final bool enableFfmpegRemux;

  /// Returns `true` if [url] or [contentType] identifies an HLS (`.m3u8`) or
  /// MPEG-DASH (`.mpd`) manifest.
  static bool isHlsOrDashUrl(String url, {String? contentType}) {
    final ct = contentType?.toLowerCase() ?? '';
    if (ct.contains('application/vnd.apple.mpegurl') ||
        ct.contains('application/x-mpegurl') ||
        ct.contains('audio/mpegurl') ||
        ct.contains('audio/x-mpegurl') ||
        ct.contains('application/dash+xml')) {
      return true;
    }
    final uri = Uri.tryParse(url);
    final path =
        (uri?.path ?? url.split('?').first.split('#').first).toLowerCase();
    return path.endsWith('.m3u8') || path.endsWith('.mpd');
  }

  /// Builds normalized request headers so `Referer`, `Origin`, `Cookie`,
  /// `User-Agent`, and custom headers are propagated to every manifest, key,
  /// init, and segment request.
  static Map<String, String> buildEffectiveHeaders({
    String? customUserAgent,
    String? referer,
    String? cookies,
    Map<String, String>? customHeaders,
  }) {
    final merged = <String, String>{};
    if (customUserAgent != null && customUserAgent.trim().isNotEmpty) {
      merged['User-Agent'] = customUserAgent.trim();
    }
    if (referer != null && referer.trim().isNotEmpty) {
      final ref = referer.trim();
      merged['Referer'] = ref;
      final refUri = Uri.tryParse(ref);
      if (refUri != null && refUri.hasScheme && refUri.host.isNotEmpty) {
        final hasDefaultPort =
            (refUri.scheme == 'https' && refUri.port == 443) ||
                (refUri.scheme == 'http' && refUri.port == 80) ||
                !refUri.hasPort;
        merged['Origin'] = hasDefaultPort
            ? '${refUri.scheme}://${refUri.host}'
            : '${refUri.scheme}://${refUri.host}:${refUri.port}';
      }
    }
    if (cookies != null && cookies.trim().isNotEmpty) {
      merged['Cookie'] = cookies.trim();
    }
    if (customHeaders != null) {
      customHeaders.forEach((k, v) {
        final key = k.trim();
        if (key.isEmpty) return;
        merged.removeWhere((ek, _) => ek.toLowerCase() == key.toLowerCase());
        merged[key] = v;
      });
    }
    return merged;
  }

  // -------------------------------------------------------------------------
  // Public Entry Point
  // -------------------------------------------------------------------------

  Future<void> download({
    required String url,
    required String tempFilePath,
    required String localFilePath,
    required CancelToken cancelToken,
    required ValueChangedProgress onProgress,
    String? customUserAgent,
    String? referer,
    String? cookies,
    String? oauthToken,
    String? authUsername,
    String? authPassword,
    Map<String, String>? customHeaders,
    bool httpsOnly = false,
    String? proxyType,
    String? proxyHost,
    int? proxyPort,
    String? proxyUsername,
    String? proxyPassword,
    String? mergedAudioUrl,
  }) async {
    final effectiveHeaders = buildEffectiveHeaders(
      customUserAgent: customUserAgent,
      referer: referer,
      cookies: cookies,
      customHeaders: customHeaders,
    );

    final dio = _injectedDio ??
        buildTransferDio(
          url: url,
          customUserAgent: customUserAgent,
          referer: referer,
          cookies: cookies,
          oauthToken: oauthToken,
          authUsername: authUsername,
          authPassword: authPassword,
          customHeaders: effectiveHeaders,
          httpsOnly: httpsOnly,
          proxyType: proxyType,
          proxyHost: proxyHost,
          proxyPort: proxyPort,
          proxyUsername: proxyUsername,
          proxyPassword: proxyPassword,
        );

    final workDir = Directory('$tempFilePath.segs');
    if (!await workDir.exists()) {
      await workDir.create(recursive: true);
    }

    var completed = false;
    try {
      final manifestUri = Uri.parse(url);
      final manifestResp = await dio.get<String>(
        manifestUri.toString(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: effectiveHeaders,
        ),
      );
      final body = manifestResp.data ?? '';
      final ct = manifestResp.headers.value('content-type');
      final isDash = ct?.toLowerCase().contains('dash+xml') == true ||
          manifestUri.path.toLowerCase().endsWith('.mpd') ||
          (body.trimLeft().startsWith('<?xml') && body.contains('<MPD'));

      if (isDash) {
        await _downloadDash(
          dio: dio,
          manifestUri: manifestUri,
          manifestXml: body,
          workDir: workDir,
          localFilePath: localFilePath,
          headers: effectiveHeaders,
          cancelToken: cancelToken,
          onProgress: onProgress,
          httpsOnly: httpsOnly,
        );
      } else {
        await _downloadHls(
          dio: dio,
          manifestUri: manifestUri,
          manifestText: body,
          workDir: workDir,
          localFilePath: localFilePath,
          headers: effectiveHeaders,
          cancelToken: cancelToken,
          onProgress: onProgress,
          mergedAudioUrl: mergedAudioUrl,
          httpsOnly: httpsOnly,
        );
      }
      completed = true;
    } finally {
      if (_injectedDio == null) {
        dio.close(force: false);
      }
      if (completed) {
        try {
          if (await workDir.exists()) {
            await workDir.delete(recursive: true);
          }
        } catch (e) {
          _log.fine('Temp segment cleanup skipped: $e');
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // HLS Download Flow
  // -------------------------------------------------------------------------

  static bool _isSameOrigin(Uri a, Uri b) {
    final portA = a.hasPort ? a.port : (a.scheme == 'https' ? 443 : 80);
    final portB = b.hasPort ? b.port : (b.scheme == 'https' ? 443 : 80);
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        portA == portB;
  }

  static Map<String, String> _headersForUri(
    Map<String, String> base,
    Uri originUri,
    Uri targetUri,
  ) {
    if (_isSameOrigin(originUri, targetUri)) return base;
    final filtered = <String, String>{};
    base.forEach((k, v) {
      final lower = k.toLowerCase();
      if (lower == 'cookie' || lower == 'authorization') return;
      filtered[k] = v;
    });
    return filtered;
  }

  static void _validateSubUri(
    Uri targetUri,
    Uri originUri, {
    bool httpsOnly = false,
  }) {
    SsrfGuard.validate(
      targetUri,
      httpsOnly: httpsOnly,
      allowPrivate: _isSameOrigin(originUri, targetUri),
    );
  }

  Future<void> _downloadHls({
    required Dio dio,
    required Uri manifestUri,
    required String manifestText,
    required Directory workDir,
    required String localFilePath,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required ValueChangedProgress onProgress,
    String? mergedAudioUrl,
    bool httpsOnly = false,
  }) async {
    Uri mediaUri = manifestUri;
    String mediaText = manifestText;
    HlsAudioRendition? audioRendition;
    List<HlsSubtitleRendition> subtitleRenditions = const [];

    if (isHlsMasterPlaylist(mediaText)) {
      final master = parseHlsMaster(mediaText, manifestUri);
      if (master.variants.isEmpty) {
        throw const FormatException('HLS master playlist has no variants');
      }
      final selectedVariant = master.variants.first;
      mediaUri = selectedVariant.uri;
      audioRendition = master.resolveAudioFor(selectedVariant);
      subtitleRenditions = master.resolveSubtitlesFor(selectedVariant);
      _validateSubUri(mediaUri, manifestUri, httpsOnly: httpsOnly);
      final resp = await dio.get<String>(
        mediaUri.toString(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: _headersForUri(headers, manifestUri, mediaUri),
        ),
      );
      mediaText = resp.data ?? '';
    }

    if (mergedAudioUrl != null && mergedAudioUrl.trim().isNotEmpty) {
      final explicitAudioUri = Uri.tryParse(mergedAudioUrl.trim());
      if (explicitAudioUri != null) {
        audioRendition = HlsAudioRendition(
          groupId: 'selected',
          name: 'Selected',
          uri: explicitAudioUri,
          isDefault: true,
        );
      }
    }

    final videoPlaylist = parseHlsMediaPlaylist(mediaText, mediaUri);
    if (videoPlaylist.segments.isEmpty) {
      throw const FormatException('HLS media playlist has no segments');
    }

    HlsMediaPlaylist? audioPlaylist;
    if (audioRendition?.uri != null) {
      try {
        final audioUri = audioRendition!.uri!;
        _validateSubUri(audioUri, manifestUri, httpsOnly: httpsOnly);
        final audioResp = await dio.get<String>(
          audioUri.toString(),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: _headersForUri(headers, manifestUri, audioUri),
          ),
        );
        final parsedAudio = parseHlsMediaPlaylist(
          audioResp.data ?? '',
          audioRendition.uri!,
        );
        if (parsedAudio.segments.isNotEmpty) {
          audioPlaylist = parsedAudio;
        }
      } catch (e) {
        _log.warning('Failed to fetch HLS separate audio playlist: $e');
      }
    }

    final totalSegments = videoPlaylist.segments.length +
        (videoPlaylist.initSegmentUri != null ? 1 : 0) +
        (audioPlaylist?.segments.length ?? 0) +
        (audioPlaylist?.initSegmentUri != null ? 1 : 0);
    final keyCache = <String, Uint8List>{};
    final tracker = _ProgressTracker(
      totalItems: totalSegments,
      onProgress: onProgress,
    );

    final videoOut = await _downloadHlsMediaPlaylist(
      dio: dio,
      originUri: manifestUri,
      playlist: videoPlaylist,
      workDir: workDir,
      prefix: 'video',
      headers: headers,
      cancelToken: cancelToken,
      tracker: tracker,
      keyCache: keyCache,
      httpsOnly: httpsOnly,
    );

    ({String path, bool isFragmentedMp4})? audioOut;
    if (audioPlaylist != null) {
      audioOut = await _downloadHlsMediaPlaylist(
        dio: dio,
        originUri: manifestUri,
        playlist: audioPlaylist,
        workDir: workDir,
        prefix: 'audio',
        headers: headers,
        cancelToken: cancelToken,
        tracker: tracker,
        keyCache: keyCache,
        httpsOnly: httpsOnly,
      );
    }

    onProgress(DownloadProgress(
      downloadedBytes: tracker.downloadedBytes,
      fileSize: tracker.downloadedBytes,
      speed: 0,
      eta: 0,
      statusMessage: audioOut != null ? 'Muxing video & audio…' : 'Finalizing media…',
      totalChunks: totalSegments,
      completedChunks: totalSegments,
      supportsResume: true,
    ));

    if (audioOut != null) {
      await _ensureParentDir(localFilePath);
      var muxed = false;
      if (enableFfmpegRemux) {
        try {
          muxed = await FFmpegMuxService.mergeVideoAudio(
            videoOut.path,
            audioOut.path,
            localFilePath,
            deleteInputsIfTemp: false,
            expectedDuration: videoPlaylist.totalDurationSeconds > 0
                ? Duration(
                    milliseconds:
                        (videoPlaylist.totalDurationSeconds * 1000).round(),
                  )
                : null,
          );
        } catch (e) {
          _log.warning('FFmpeg HLS mux failed, falling back to video track: $e');
        }
      }
      if (!muxed) {
        if (enableFfmpegRemux) {
          throw StateError(
            'FFmpeg failed to mux separate HLS video and audio tracks',
          );
        }
        await _finalizeSingleStream(
          inputPath: videoOut.path,
          outputPath: localFilePath,
          isFragmentedMp4: videoOut.isFragmentedMp4,
        );
      }
    } else {
      await _finalizeSingleStream(
        inputPath: videoOut.path,
        outputPath: localFilePath,
        isFragmentedMp4: videoOut.isFragmentedMp4,
      );
    }

    if (subtitleRenditions.isNotEmpty) {
      await _downloadSubtitleSidecars(
        dio: dio,
        originUri: manifestUri,
        subtitles: subtitleRenditions,
        localFilePath: localFilePath,
        headers: headers,
        cancelToken: cancelToken,
        httpsOnly: httpsOnly,
      );
    }
  }

  Future<void> _downloadSubtitleSidecars({
    required Dio dio,
    required Uri originUri,
    required List<HlsSubtitleRendition> subtitles,
    required String localFilePath,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    bool httpsOnly = false,
  }) async {
    final seenLangs = <String>{};
    final baseNoExt = p.withoutExtension(localFilePath);
    for (final sub in subtitles) {
      if (cancelToken.isCancelled) return;
      final subUri = sub.uri;
      if (subUri == null) continue;
      final rawLang = (sub.language?.trim().isNotEmpty == true)
          ? sub.language!.trim()
          : (sub.name.trim().isNotEmpty ? sub.name.trim() : 'und');
      final safeLang = rawLang
          .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
          .replaceAll(RegExp(r'_+'), '_');
      if (safeLang.isEmpty || !seenLangs.add(safeLang.toLowerCase())) continue;

      try {
        _validateSubUri(subUri, originUri, httpsOnly: httpsOnly);
        final resp = await dio.get<String>(
          subUri.toString(),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: _headersForUri(headers, originUri, subUri),
          ),
        );
        final body = resp.data ?? '';
        if (body.trim().isEmpty) continue;

        String subtitleText;
        if (body.contains('#EXTINF:')) {
          final subPl = parseHlsMediaPlaylist(body, subUri);
          final buf = StringBuffer();
          for (var i = 0; i < subPl.segments.length; i++) {
            final seg = subPl.segments[i];
            final segBytes = await _fetchBytesWithRetry(
              dio: dio,
              originUri: originUri,
              uri: seg.uri,
              headers: headers,
              cancelToken: cancelToken,
              byteRangeStart: seg.byteRangeStart,
              byteRangeEnd: seg.byteRangeEnd,
              httpsOnly: httpsOnly,
            );
            var chunk = utf8.decode(segBytes, allowMalformed: true);
            if (i > 0) {
              chunk = chunk.replaceFirst(RegExp(r'^\s*WEBVTT[^\n]*\n+'), '');
            }
            if (buf.isNotEmpty && !buf.toString().endsWith('\n')) {
              buf.writeln();
            }
            buf.write(chunk);
          }
          subtitleText = buf.toString();
        } else {
          subtitleText = body;
        }

        if (subtitleText.trim().isEmpty) continue;
        final isSrt = subUri.path.toLowerCase().endsWith('.srt') ||
            (!subtitleText.trimLeft().startsWith('WEBVTT') &&
                RegExp(r'\d{2}:\d{2}:\d{2},\d{3}\s*-->').hasMatch(subtitleText));
        final ext = isSrt ? 'srt' : 'vtt';
        final outFile = File('$baseNoExt.$safeLang.$ext');
        await _writeFileAtomic(outFile, Uint8List.fromList(utf8.encode(subtitleText)));
      } catch (e) {
        _log.fine('Subtitle sidecar ($safeLang) skipped: $e');
      }
    }
  }

  Future<({String path, bool isFragmentedMp4})> _downloadHlsMediaPlaylist({
    required Dio dio,
    required Uri originUri,
    required HlsMediaPlaylist playlist,
    required Directory workDir,
    required String prefix,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required _ProgressTracker tracker,
    required Map<String, Uint8List> keyCache,
    bool httpsOnly = false,
  }) async {
    final orderedPaths = <String>[];

    // Collect distinct #EXT-X-MAP init segments in order (supports mid-playlist
    // init changes across discontinuities).
    final initPathsByKey = <String, String>{};
    final hasAnyInit = playlist.initSegmentUri != null ||
        playlist.segments.any((s) => s.initUri != null);

    Future<String> ensureInitSegment(
      Uri initUri,
      int? rangeStart,
      int? rangeEnd,
    ) async {
      final key = '${initUri.toString()}|$rangeStart|$rangeEnd';
      final cached = initPathsByKey[key];
      if (cached != null) return cached;
      final idx = initPathsByKey.length;
      final initPath = p.join(
        workDir.path,
        idx == 0 ? '${prefix}_init.mp4' : '${prefix}_init_$idx.mp4',
      );
      final initFile = File(initPath);
      if (await initFile.exists() && await initFile.length() > 0) {
        if (idx == 0) tracker.markItemDone(await initFile.length());
      } else {
        final bytes = await _fetchBytesWithRetry(
          dio: dio,
          originUri: originUri,
          uri: initUri,
          headers: headers,
          cancelToken: cancelToken,
          byteRangeStart: rangeStart,
          byteRangeEnd: rangeEnd,
          httpsOnly: httpsOnly,
        );
        await _writeFileAtomic(initFile, bytes);
        if (idx == 0) tracker.markItemDone(bytes.length);
      }
      initPathsByKey[key] = initPath;
      return initPath;
    }

    // Pre-fetch each distinct init segment referenced by segments (or playlist).
    final segInitKeys = List<String?>.filled(playlist.segments.length, null);
    for (var i = 0; i < playlist.segments.length; i++) {
      final seg = playlist.segments[i];
      final initUri = seg.initUri ?? playlist.initSegmentUri;
      if (initUri != null) {
        final rStart = seg.initUri != null
            ? seg.initByteRangeStart
            : playlist.initByteRangeStart;
        final rEnd = seg.initUri != null
            ? seg.initByteRangeEnd
            : playlist.initByteRangeEnd;
        final key = '${initUri.toString()}|$rStart|$rEnd';
        segInitKeys[i] = key;
        if (!initPathsByKey.containsKey(key)) {
          await ensureInitSegment(initUri, rStart, rEnd);
        }
      }
    }

    final segPaths = List<String?>.filled(playlist.segments.length, null);
    await _runConcurrentPool(
      itemCount: playlist.segments.length,
      workers: concurrency,
      cancelToken: cancelToken,
      task: (index) async {
        final ext = hasAnyInit ? 'm4s' : 'ts';
        final segFile = File(
          p.join(
            workDir.path,
            '${prefix}_${index.toString().padLeft(6, '0')}.$ext',
          ),
        );
        if (await segFile.exists() && await segFile.length() > 0) {
          segPaths[index] = segFile.path;
          tracker.markItemDone(await segFile.length());
          return;
        }
        final seg = playlist.segments[index];
        var bytes = await _fetchBytesWithRetry(
          dio: dio,
          originUri: originUri,
          uri: seg.uri,
          headers: headers,
          cancelToken: cancelToken,
          byteRangeStart: seg.byteRangeStart,
          byteRangeEnd: seg.byteRangeEnd,
          httpsOnly: httpsOnly,
        );
        if (seg.key != null && seg.key!.isAes128) {
          final keyUriStr = seg.key!.uri!.toString();
          final keyBytes = keyCache[keyUriStr] ??
              await _fetchBytesWithRetry(
                dio: dio,
                originUri: originUri,
                uri: seg.key!.uri!,
                headers: headers,
                cancelToken: cancelToken,
                httpsOnly: httpsOnly,
              );
          keyCache[keyUriStr] = keyBytes;
          final iv = resolveHlsIv(seg.key!.ivHex, seg.sequenceNumber);
          bytes = decryptAes128Cbc(bytes, keyBytes, iv);
        }
        await _writeFileAtomic(segFile, bytes);
        segPaths[index] = segFile.path;
        tracker.markItemDone(bytes.length);
      },
    );

    String? lastEmittedInitKey;
    for (var i = 0; i < segPaths.length; i++) {
      final segPath = segPaths[i];
      if (segPath == null) continue;
      final initKey = segInitKeys[i];
      if (initKey != null && initKey != lastEmittedInitKey) {
        final initPath = initPathsByKey[initKey];
        if (initPath != null) {
          orderedPaths.add(initPath);
          lastEmittedInitKey = initKey;
        }
      }
      orderedPaths.add(segPath);
    }

    final rawPath = p.join(
      workDir.path,
      hasAnyInit ? '${prefix}_combined.mp4' : '${prefix}_combined.ts',
    );
    await _concatenateFiles(orderedPaths, rawPath);
    return (path: rawPath, isFragmentedMp4: hasAnyInit);
  }

  // -------------------------------------------------------------------------
  // DASH Download Flow
  // -------------------------------------------------------------------------

  Future<void> _downloadDash({
    required Dio dio,
    required Uri manifestUri,
    required String manifestXml,
    required Directory workDir,
    required String localFilePath,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required ValueChangedProgress onProgress,
    bool httpsOnly = false,
  }) async {
    final manifest = parseDashMpd(manifestXml, manifestUri);
    final video = manifest.video;
    final audio = manifest.audio;
    if (video == null && audio == null) {
      throw const FormatException('DASH MPD has no playable representations');
    }

    final totalItems = (video?.segmentUris.length ?? 0) +
        (video?.initUri != null ? 1 : 0) +
        (audio?.segmentUris.length ?? 0) +
        (audio?.initUri != null ? 1 : 0);

    final tracker = _ProgressTracker(
      totalItems: totalItems,
      onProgress: onProgress,
    );

    Future<String> downloadRep(DashRepresentation rep, String prefix) async {
      final parts = <String>[];
      if (rep.initUri != null) {
        final initFile = File(p.join(workDir.path, '${prefix}_init.mp4'));
        if (await initFile.exists() && await initFile.length() > 0) {
          parts.add(initFile.path);
          tracker.markItemDone(await initFile.length());
        } else {
          final bytes = await _fetchBytesWithRetry(
            dio: dio,
            originUri: manifestUri,
            uri: rep.initUri!,
            headers: headers,
            cancelToken: cancelToken,
            httpsOnly: httpsOnly,
          );
          await _writeFileAtomic(initFile, bytes);
          parts.add(initFile.path);
          tracker.markItemDone(bytes.length);
        }
      }

      final segPaths = List<String?>.filled(rep.segmentUris.length, null);
      await _runConcurrentPool(
        itemCount: rep.segmentUris.length,
        workers: concurrency,
        cancelToken: cancelToken,
        task: (index) async {
          final file = File(p.join(
            workDir.path,
            '${prefix}_${index.toString().padLeft(6, '0')}.m4s',
          ));
          if (await file.exists() && await file.length() > 0) {
            segPaths[index] = file.path;
            tracker.markItemDone(await file.length());
            return;
          }
          final bytes = await _fetchBytesWithRetry(
            dio: dio,
            originUri: manifestUri,
            uri: rep.segmentUris[index],
            headers: headers,
            cancelToken: cancelToken,
            httpsOnly: httpsOnly,
          );
          await _writeFileAtomic(file, bytes);
          segPaths[index] = file.path;
          tracker.markItemDone(bytes.length);
        },
      );
      parts.addAll(segPaths.whereType<String>());
      final outPath = p.join(workDir.path, '${prefix}_combined.mp4');
      await _concatenateFiles(parts, outPath);
      return outPath;
    }

    String? videoPath;
    String? audioPath;
    if (video != null) videoPath = await downloadRep(video, 'video');
    if (audio != null) audioPath = await downloadRep(audio, 'audio');

    if (videoPath != null && audioPath != null) {
      await _ensureParentDir(localFilePath);
      var muxed = false;
      if (enableFfmpegRemux) {
        try {
          muxed = await FFmpegMuxService.mergeVideoAudio(
            videoPath,
            audioPath,
            localFilePath,
            deleteInputsIfTemp: false,
            expectedDuration: manifest.duration,
          );
        } catch (e) {
          _log.warning('FFmpeg DASH mux failed, falling back to video track: $e');
        }
      }
      if (!muxed) {
        if (enableFfmpegRemux) {
          throw StateError(
            'FFmpeg failed to mux separate DASH video and audio tracks',
          );
        }
        await _copyOrReplace(videoPath, localFilePath);
      }
    } else {
      final onlyPath = videoPath ?? audioPath!;
      await _finalizeSingleStream(
        inputPath: onlyPath,
        outputPath: localFilePath,
        isFragmentedMp4: true,
      );
    }
  }

  // -------------------------------------------------------------------------
  // HLS Parsers (pure static for unit testing)
  // -------------------------------------------------------------------------

  static bool isHlsMasterPlaylist(String text) =>
      text.contains('#EXT-X-STREAM-INF');

  static HlsMasterPlaylist parseHlsMaster(String text, Uri baseUri) {
    final lines = const LineSplitter().convert(text);
    final variants = <HlsVariant>[];
    final audioRenditions = <HlsAudioRendition>[];
    final subtitleRenditions = <HlsSubtitleRendition>[];

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-MEDIA:')) {
        final attrs =
            _parseAttributeList(line.substring('#EXT-X-MEDIA:'.length));
        final mediaType = (attrs['TYPE'] ?? '').toUpperCase();
        final groupId = attrs['GROUP-ID'] ?? '';
        final name = attrs['NAME'] ?? groupId;
        final uriAttr = attrs['URI'];
        final resolvedUri = (uriAttr != null && uriAttr.isNotEmpty)
            ? baseUri.resolve(uriAttr)
            : null;
        if (mediaType == 'AUDIO') {
          audioRenditions.add(HlsAudioRendition(
            groupId: groupId,
            name: name,
            language: attrs['LANGUAGE'],
            uri: resolvedUri,
            isDefault: (attrs['DEFAULT'] ?? '').toUpperCase() == 'YES',
            autoSelect: (attrs['AUTOSELECT'] ?? '').toUpperCase() == 'YES',
          ));
        } else if (mediaType == 'SUBTITLES') {
          subtitleRenditions.add(HlsSubtitleRendition(
            groupId: groupId,
            name: name.isNotEmpty ? name : 'Subtitles',
            language: attrs['LANGUAGE'],
            uri: resolvedUri,
            isDefault: (attrs['DEFAULT'] ?? '').toUpperCase() == 'YES',
            autoSelect: (attrs['AUTOSELECT'] ?? '').toUpperCase() == 'YES',
          ));
        }
        continue;
      }
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      final attrs =
          _parseAttributeList(line.substring('#EXT-X-STREAM-INF:'.length));
      final bw = int.tryParse(
              attrs['BANDWIDTH'] ?? attrs['AVERAGE-BANDWIDTH'] ?? '') ??
          0;
      int? width;
      int? height;
      final res = attrs['RESOLUTION'];
      if (res != null && res.contains('x')) {
        final parts = res.split('x');
        width = int.tryParse(parts[0]);
        height = int.tryParse(parts[1]);
      }

      for (var j = i + 1; j < lines.length; j++) {
        final next = lines[j].trim();
        if (next.isEmpty || next.startsWith('#')) continue;
        variants.add(HlsVariant(
          uri: baseUri.resolve(next),
          bandwidth: bw,
          width: width,
          height: height,
          codecs: attrs['CODECS'],
          audioGroupId: attrs['AUDIO'],
          subtitleGroupId: attrs['SUBTITLES'],
        ));
        i = j;
        break;
      }
    }

    variants.sort((a, b) {
      final bwCmp = b.bandwidth.compareTo(a.bandwidth);
      if (bwCmp != 0) return bwCmp;
      return b.pixelCount.compareTo(a.pixelCount);
    });
    return HlsMasterPlaylist(
      variants: variants,
      audioRenditions: audioRenditions,
      subtitleRenditions: subtitleRenditions,
    );
  }

  static List<HlsVariant> parseHlsMasterPlaylist(String text, Uri baseUri) =>
      parseHlsMaster(text, baseUri).variants;

  static String _formatVariantLabel(int? height, int bandwidth) {
    final res = (height != null && height > 0) ? '${height}p' : 'Stream';
    if (bandwidth >= 1000000) {
      return '$res • ${(bandwidth / 1000000).toStringAsFixed(1)} Mbps';
    }
    if (bandwidth > 0) {
      return '$res • ${(bandwidth / 1000).round()} kbps';
    }
    return res;
  }

  static List<StreamVariantOption> parseMasterVariants(
    String text,
    Uri baseUri,
  ) {
    final master = parseHlsMaster(text, baseUri);
    return master.variants
        .map((v) => StreamVariantOption(
              label: _formatVariantLabel(v.height, v.bandwidth),
              uri: v.uri,
              bandwidth: v.bandwidth,
              width: v.width,
              height: v.height,
              codecs: v.codecs,
              audioUri: master.resolveAudioFor(v)?.uri,
              audioGroupId: v.audioGroupId,
            ))
        .toList();
  }

  static Future<
      ({
        List<StreamVariantOption> variants,
        List<HlsAudioRendition> audioRenditions,
      })> inspectStream(
    String url, {
    Dio? dio,
    Map<String, String>? headers,
    String? referer,
    String? cookies,
    String? customUserAgent,
    CancelToken? cancelToken,
  }) async {
    final effectiveHeaders = buildEffectiveHeaders(
      customUserAgent: customUserAgent,
      referer: referer,
      cookies: cookies,
      customHeaders: headers,
    );
    final client = dio ??
        Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 15),
        ));
    try {
      final uri = Uri.parse(url);
      final resp = await client.get<String>(
        uri.toString(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: effectiveHeaders,
        ),
      );
      final body = resp.data ?? '';
      final ct = resp.headers.value('content-type');
      final isDash = ct?.toLowerCase().contains('dash+xml') == true ||
          uri.path.toLowerCase().endsWith('.mpd') ||
          (body.trimLeft().startsWith('<?xml') && body.contains('<MPD'));
      if (isDash) {
        return (
          variants: parseDashVariants(body, uri),
          audioRenditions: const <HlsAudioRendition>[],
        );
      }
      if (isHlsMasterPlaylist(body)) {
        final master = parseHlsMaster(body, uri);
        final variants = master.variants
            .map((v) => StreamVariantOption(
                  label: _formatVariantLabel(v.height, v.bandwidth),
                  uri: v.uri,
                  bandwidth: v.bandwidth,
                  width: v.width,
                  height: v.height,
                  codecs: v.codecs,
                  audioUri: master.resolveAudioFor(v)?.uri,
                  audioGroupId: v.audioGroupId,
                ))
            .toList();
        return (
          variants: variants,
          audioRenditions:
              master.audioRenditions.where((a) => a.uri != null).toList(),
        );
      }
      return (
        variants: const <StreamVariantOption>[],
        audioRenditions: const <HlsAudioRendition>[],
      );
    } finally {
      if (dio == null) client.close(force: false);
    }
  }

  static Future<List<StreamVariantOption>> listVariants(
    String url, {
    Dio? dio,
    Map<String, String>? headers,
    String? referer,
    String? cookies,
    String? customUserAgent,
    CancelToken? cancelToken,
  }) async {
    final info = await inspectStream(
      url,
      dio: dio,
      headers: headers,
      referer: referer,
      cookies: cookies,
      customUserAgent: customUserAgent,
      cancelToken: cancelToken,
    );
    return info.variants;
  }

  static HlsMediaPlaylist parseHlsMediaPlaylist(String text, Uri baseUri) {
    final lines = const LineSplitter().convert(text);
    var mediaSequence = 0;
    var targetDuration = 0.0;
    var totalDuration = 0.0;
    var isEndList = false;
    Uri? initUri;
    int? initByteRangeStart;
    int? initByteRangeEnd;
    HlsKeyInfo? currentKey;
    double pendingDuration = 0.0;
    String? pendingByteRangeRaw;
    final lastEndByUri = <String, int>{};
    final segments = <HlsSegment>[];

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSequence = int.tryParse(
                line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim()) ??
            0;
      } else if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        targetDuration = double.tryParse(
                line.substring('#EXT-X-TARGETDURATION:'.length).trim()) ??
            0.0;
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = _parseAttributeList(line.substring('#EXT-X-MAP:'.length));
        final uriAttr = attrs['URI'];
        if (uriAttr != null && uriAttr.isNotEmpty) {
          initUri = baseUri.resolve(uriAttr);
          final brAttr = attrs['BYTERANGE'];
          if (brAttr != null && brAttr.isNotEmpty) {
            final parsedBr = _parseByteRange(brAttr, lastEndExclusive: 0);
            initByteRangeStart = parsedBr?.start;
            initByteRangeEnd = parsedBr?.end;
          } else {
            initByteRangeStart = null;
            initByteRangeEnd = null;
          }
        }
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final attrs = _parseAttributeList(line.substring('#EXT-X-KEY:'.length));
        final method = (attrs['METHOD'] ?? 'NONE').toUpperCase();
        final uriAttr = attrs['URI'];
        currentKey = method == 'NONE'
            ? null
            : HlsKeyInfo(
                method: method,
                uri: uriAttr != null && uriAttr.isNotEmpty
                    ? baseUri.resolve(uriAttr)
                    : null,
                ivHex: attrs['IV'],
              );
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        pendingByteRangeRaw =
            line.substring('#EXT-X-BYTERANGE:'.length).trim();
      } else if (line.startsWith('#EXTINF:')) {
        final durPart =
            line.substring('#EXTINF:'.length).split(',').first.trim();
        pendingDuration = double.tryParse(durPart) ?? 0.0;
      } else if (line == '#EXT-X-ENDLIST') {
        isEndList = true;
      } else if (!line.startsWith('#')) {
        final segUri = baseUri.resolve(line);
        ({int start, int end})? resolvedRange;
        if (pendingByteRangeRaw != null) {
          final uriKey = segUri.toString();
          resolvedRange = _parseByteRange(
            pendingByteRangeRaw,
            lastEndExclusive: lastEndByUri[uriKey],
          );
          if (resolvedRange != null) {
            lastEndByUri[uriKey] = resolvedRange.end + 1;
          }
          pendingByteRangeRaw = null;
        }
        segments.add(HlsSegment(
          uri: segUri,
          sequenceNumber: mediaSequence + segments.length,
          durationSeconds: pendingDuration,
          key: currentKey,
          initUri: initUri,
          initByteRangeStart: initByteRangeStart,
          initByteRangeEnd: initByteRangeEnd,
          byteRangeStart: resolvedRange?.start,
          byteRangeEnd: resolvedRange?.end,
        ));
        totalDuration += pendingDuration;
        pendingDuration = 0.0;
      }
    }

    return HlsMediaPlaylist(
      segments: segments,
      initSegmentUri: initUri,
      initByteRangeStart: initByteRangeStart,
      initByteRangeEnd: initByteRangeEnd,
      targetDurationSeconds: targetDuration,
      totalDurationSeconds: totalDuration,
      isEndList: isEndList,
    );
  }

  /// Resolves an AES-128 IV from explicit hex (`0x...`) or falls back to the
  /// 128-bit big-endian encoding of [sequenceNumber] per RFC 8216 §5.2.
  static Uint8List resolveHlsIv(String? ivHex, int sequenceNumber) {
    final iv = Uint8List(16);
    if (ivHex != null && ivHex.trim().isNotEmpty) {
      var clean = ivHex.trim();
      if (clean.toLowerCase().startsWith('0x')) {
        clean = clean.substring(2);
      }
      clean = clean.padLeft(32, '0');
      for (var i = 0; i < 16; i++) {
        iv[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return iv;
    }
    final bd = ByteData.sublistView(iv);
    bd.setUint64(8, sequenceNumber, Endian.big);
    return iv;
  }

  static Uint8List decryptAes128Cbc(
    Uint8List cipherText,
    Uint8List keyBytes,
    Uint8List ivBytes,
  ) {
    final key = enc.Key(keyBytes);
    final iv = enc.IV(ivBytes);
    final encrypter = enc.Encrypter(
      enc.AES(key, mode: enc.AESMode.cbc, padding: 'PKCS7'),
    );
    return Uint8List.fromList(
      encrypter.decryptBytes(enc.Encrypted(cipherText), iv: iv),
    );
  }

  static ({int start, int end})? _parseByteRange(
    String raw, {
    int? lastEndExclusive,
  }) {
    final parts = raw.trim().split('@');
    final length = int.tryParse(parts[0].trim());
    if (length == null || length <= 0) return null;
    final offset = parts.length > 1
        ? int.tryParse(parts[1].trim())
        : lastEndExclusive;
    if (offset == null || offset < 0) return null;
    return (start: offset, end: offset + length - 1);
  }

  static Map<String, String> _parseAttributeList(String input) {
    final result = <String, String>{};
    final re = RegExp(r'([A-Z0-9\-]+)=("([^"]*)"|[^,]*)');
    for (final m in re.allMatches(input)) {
      final k = m.group(1)!;
      final v = m.group(3) ?? m.group(2) ?? '';
      result[k] = v;
    }
    return result;
  }

  // -------------------------------------------------------------------------
  // DASH MPD Parser (pure Dart, no external xml package)
  // -------------------------------------------------------------------------

  static DashManifest parseDashMpd(String xml, Uri manifestUri) {
    final mpdAttrs = _extractTagAttrs(xml, 'MPD');
    final duration = _parseIsoDuration(mpdAttrs['mediaPresentationDuration']);
    final mpdBase = _resolveBaseUrl(xml, manifestUri);

    final videoReps = <DashRepresentation>[];
    final audioReps = <DashRepresentation>[];

    final adaptationRe = RegExp(
      r'<AdaptationSet\b([^>]*)>([\s\S]*?)</AdaptationSet>',
      caseSensitive: false,
    );

    for (final aMatch in adaptationRe.allMatches(xml)) {
      final aAttrs = _parseXmlAttrs(aMatch.group(1) ?? '');
      final aBody = aMatch.group(2) ?? '';
      final aMime = aAttrs['mimeType'] ?? '';
      final aBase = _resolveBaseUrl(aBody, mpdBase);
      final aTpl = _extractTagWithBody(aBody, 'SegmentTemplate');
      final aTemplate = aTpl?.attrs ?? const <String, String>{};
      final aSegListMatch = RegExp(
        r'<SegmentList\b([^>]*)>([\s\S]*?)</SegmentList>',
        caseSensitive: false,
      ).firstMatch(aBody);

      final repRe = RegExp(
        r'<Representation\b([^>]*)(?:/>|>([\s\S]*?)</Representation>)',
        caseSensitive: false,
      );

      for (final rMatch in repRe.allMatches(aBody)) {
        final rAttrs = _parseXmlAttrs(rMatch.group(1) ?? '');
        final rBody = rMatch.group(2) ?? '';
        final id = rAttrs['id'] ?? '';
        final mime = rAttrs['mimeType'] ?? aMime;
        final bw = int.tryParse(rAttrs['bandwidth'] ?? '') ?? 0;
        final width = int.tryParse(rAttrs['width'] ?? '');
        final height = int.tryParse(rAttrs['height'] ?? '');
        final codecs = rAttrs['codecs'];
        final rBase = _resolveBaseUrl(rBody, aBase);

        Uri? initUri;
        final segUris = <Uri>[];

        // 1) SegmentTemplate (Representation overrides AdaptationSet)
        final rTpl = _extractTagWithBody(rBody, 'SegmentTemplate');
        final rTemplate = rTpl?.attrs ?? const <String, String>{};
        final tpl =
            rTemplate.isNotEmpty ? {...aTemplate, ...rTemplate} : aTemplate;
        final timelineXml =
            (rTpl != null && rTpl.body.contains('<SegmentTimeline'))
                ? rTpl.body
                : (aTpl?.body ?? '');

        if (tpl.isNotEmpty && tpl['media'] != null) {
          final initTpl = tpl['initialization'];
          if (initTpl != null && initTpl.isNotEmpty) {
            initUri = rBase.resolve(
              _applyDashTemplate(initTpl, representationId: id),
            );
          }
          final startNum = int.tryParse(tpl['startNumber'] ?? '') ?? 1;
          final timescale = int.tryParse(tpl['timescale'] ?? '') ?? 1;

          final timelineMatch = RegExp(
            r'<SegmentTimeline\b[^>]*>([\s\S]*?)</SegmentTimeline>',
            caseSensitive: false,
          ).firstMatch(timelineXml);
          if (timelineMatch != null) {
            final timelineBody = timelineMatch.group(1) ?? '';
            final sMatches =
                RegExp(r'<S\b([^>]*)/?>', caseSensitive: false)
                    .allMatches(timelineBody)
                    .toList();
            var currentTime = 0;
            var segNumber = startNum;
            final totalTicks = (duration != null && timescale > 0)
                ? (duration.inMilliseconds * timescale / 1000.0).round()
                : 0;
            for (var si = 0; si < sMatches.length; si++) {
              final sAttrs = _parseXmlAttrs(sMatches[si].group(1) ?? '');
              final tAttr = int.tryParse(sAttrs['t'] ?? '');
              if (tAttr != null) currentTime = tAttr;
              final dAttr = int.tryParse(sAttrs['d'] ?? '') ?? 0;
              if (dAttr <= 0) continue;
              final rAttr = int.tryParse(sAttrs['r'] ?? '') ?? 0;
              int repeatCount;
              if (rAttr >= 0) {
                repeatCount = rAttr + 1;
              } else {
                int? nextT;
                if (si + 1 < sMatches.length) {
                  final nextAttrs =
                      _parseXmlAttrs(sMatches[si + 1].group(1) ?? '');
                  nextT = int.tryParse(nextAttrs['t'] ?? '');
                }
                final endTick = (nextT != null && nextT > currentTime)
                    ? nextT
                    : totalTicks;
                repeatCount = endTick > currentTime
                    ? ((endTick - currentTime) / dAttr).ceil()
                    : 1;
              }
              const maxDashSegments = 50000;
              final boundedRepeat = repeatCount.clamp(
                0,
                math.max(0, maxDashSegments - segUris.length),
              );
              for (var k = 0; k < boundedRepeat; k++) {
                segUris.add(
                  rBase.resolve(
                    _applyDashTemplate(
                      tpl['media']!,
                      representationId: id,
                      number: segNumber,
                      time: currentTime,
                    ),
                  ),
                );
                currentTime += dAttr;
                segNumber++;
              }
              if (segUris.length >= maxDashSegments) break;
            }
          } else {
            const maxDashSegments = 50000;
            final segDur = int.tryParse(tpl['duration'] ?? '') ?? 0;
            final totalSecs =
                duration != null ? duration.inMilliseconds / 1000.0 : 0.0;
            final rawCount = (segDur > 0 && timescale > 0 && totalSecs > 0)
                ? (totalSecs * timescale / segDur).ceil()
                : 0;
            final count = rawCount.clamp(0, maxDashSegments);
            for (var n = 0; n < count; n++) {
              final numVal = startNum + n;
              segUris.add(
                rBase.resolve(
                  _applyDashTemplate(
                    tpl['media']!,
                    representationId: id,
                    number: numVal,
                  ),
                ),
              );
            }
          }
        } else {
          // 2) SegmentList
          final rSegListMatch = RegExp(
            r'<SegmentList\b([^>]*)>([\s\S]*?)</SegmentList>',
            caseSensitive: false,
          ).firstMatch(rBody);
          final listMatch = rSegListMatch ?? aSegListMatch;
          if (listMatch != null) {
            final listBody = listMatch.group(2) ?? '';
            final initAttrs = _extractTagAttrs(listBody, 'Initialization');
            final initSrc = initAttrs['sourceURL'];
            if (initSrc != null && initSrc.isNotEmpty) {
              initUri = rBase.resolve(initSrc);
            }
            final segUrlRe = RegExp(
              r'<SegmentURL\b([^>]*)/?>',
              caseSensitive: false,
            );
            for (final sm in segUrlRe.allMatches(listBody)) {
              final sAttrs = _parseXmlAttrs(sm.group(1) ?? '');
              final mediaAttr = sAttrs['media'];
              if (mediaAttr != null && mediaAttr.isNotEmpty) {
                segUris.add(rBase.resolve(mediaAttr));
              }
            }
          } else {
            // 3) SegmentBase / single-file BaseURL representation (e.g. YouTube/Vimeo DASH)
            final rSegBaseMatch = RegExp(
              r'<SegmentBase\b([^>]*)(?:>([\s\S]*?)</SegmentBase>|/>)',
              caseSensitive: false,
            ).firstMatch(rBody);
            final aSegBaseMatch = RegExp(
              r'<SegmentBase\b([^>]*)(?:>([\s\S]*?)</SegmentBase>|/>)',
              caseSensitive: false,
            ).firstMatch(aBody);
            final segBase = rSegBaseMatch ?? aSegBaseMatch;
            if (segBase != null || rBase != manifestUri) {
              if (segBase != null) {
                final sbBody = segBase.group(2) ?? '';
                final initAttrs = _extractTagAttrs(sbBody, 'Initialization');
                final initSrc = initAttrs['sourceURL'];
                if (initSrc != null && initSrc.isNotEmpty) {
                  initUri = rBase.resolve(initSrc);
                }
              }
              segUris.add(rBase);
            }
          }
        }

        if (segUris.isEmpty) continue;
        final rep = DashRepresentation(
          id: id,
          mimeType: mime,
          bandwidth: bw,
          segmentUris: segUris,
          initUri: initUri,
          width: width,
          height: height,
          codecs: codecs,
        );
        if (rep.isVideo) {
          videoReps.add(rep);
        } else if (rep.isAudio) {
          audioReps.add(rep);
        }
      }
    }

    videoReps.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    audioReps.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));

    return DashManifest(
      video: videoReps.isNotEmpty ? videoReps.first : null,
      audio: audioReps.isNotEmpty ? audioReps.first : null,
      duration: duration,
    );
  }

  static List<StreamVariantOption> parseDashVariants(
    String xml,
    Uri manifestUri,
  ) {
    final reps = <DashRepresentation>[];
    final adaptationRe = RegExp(
      r'<AdaptationSet\b([^>]*)>([\s\S]*?)</AdaptationSet>',
      caseSensitive: false,
    );
    for (final aMatch in adaptationRe.allMatches(xml)) {
      final aAttrs = _parseXmlAttrs(aMatch.group(1) ?? '');
      final aBody = aMatch.group(2) ?? '';
      final aMime = aAttrs['mimeType'] ?? '';
      final repRe = RegExp(
        r'<Representation\b([^>]*)(?:/>|>([\s\S]*?)</Representation>)',
        caseSensitive: false,
      );
      for (final rMatch in repRe.allMatches(aBody)) {
        final rAttrs = _parseXmlAttrs(rMatch.group(1) ?? '');
        final mime = rAttrs['mimeType'] ?? aMime;
        final width = int.tryParse(rAttrs['width'] ?? '');
        final height = int.tryParse(rAttrs['height'] ?? '');
        final bw = int.tryParse(rAttrs['bandwidth'] ?? '') ?? 0;
        final isVideo =
            mime.toLowerCase().startsWith('video/') || (width != null && height != null);
        if (!isVideo) continue;
        reps.add(DashRepresentation(
          id: rAttrs['id'] ?? '',
          mimeType: mime,
          bandwidth: bw,
          segmentUris: const [],
          width: width,
          height: height,
          codecs: rAttrs['codecs'],
        ));
      }
    }
    reps.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
    return reps
        .map((r) => StreamVariantOption(
              label: _formatVariantLabel(r.height, r.bandwidth),
              uri: manifestUri,
              bandwidth: r.bandwidth,
              width: r.width,
              height: r.height,
              codecs: r.codecs,
            ))
        .toList();
  }

  static ({Map<String, String> attrs, String body})? _extractTagWithBody(
    String xml,
    String tagName,
  ) {
    final m = RegExp(
      '<$tagName\\b([^>]*)(?:/>|>([\\s\\S]*?)</$tagName>)',
      caseSensitive: false,
    ).firstMatch(xml);
    if (m == null) return null;
    return (attrs: _parseXmlAttrs(m.group(1) ?? ''), body: m.group(2) ?? '');
  }

  static String _applyDashTemplate(
    String template, {
    required String representationId,
    int? number,
    int? time,
  }) {
    var out = template.replaceAll(r'$RepresentationID$', representationId);
    if (number != null) {
      out = out.replaceAllMapped(
        RegExp(r'\$Number(?:%0(\d+)d)?\$'),
        (m) {
          final pad = int.tryParse(m.group(1) ?? '');
          return pad != null ? number.toString().padLeft(pad, '0') : '$number';
        },
      );
    }
    if (time != null) {
      out = out.replaceAllMapped(
        RegExp(r'\$Time(?:%0(\d+)d)?\$'),
        (m) {
          final pad = int.tryParse(m.group(1) ?? '');
          return pad != null ? time.toString().padLeft(pad, '0') : '$time';
        },
      );
    }
    return out;
  }

  static Uri _resolveBaseUrl(String xmlFragment, Uri fallback) {
    final m = RegExp(r'<BaseURL\b[^>]*>([^<]+)</BaseURL>', caseSensitive: false)
        .firstMatch(xmlFragment);
    if (m == null) return fallback;
    final raw = m.group(1)?.trim() ?? '';
    if (raw.isEmpty) return fallback;
    return fallback.resolve(raw);
  }

  static Map<String, String> _extractTagAttrs(String xml, String tagName) {
    final m = RegExp('<$tagName\\b([^>]*)/?>', caseSensitive: false)
        .firstMatch(xml);
    if (m == null) return const {};
    return _parseXmlAttrs(m.group(1) ?? '');
  }

  static Map<String, String> _parseXmlAttrs(String raw) {
    final result = <String, String>{};
    final re = RegExp(r'''([A-Za-z0-9_:\-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''');
    for (final m in re.allMatches(raw)) {
      result[m.group(1)!] = m.group(2) ?? m.group(3) ?? '';
    }
    return result;
  }

  static Duration? _parseIsoDuration(String? iso) {
    if (iso == null || iso.trim().isEmpty) return null;
    final m = RegExp(
      r'^PT(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?$',
      caseSensitive: false,
    ).firstMatch(iso.trim());
    if (m == null) return null;
    final hours = double.tryParse(m.group(1) ?? '') ?? 0.0;
    final mins = double.tryParse(m.group(2) ?? '') ?? 0.0;
    final secs = double.tryParse(m.group(3) ?? '') ?? 0.0;
    final totalMs = ((hours * 3600 + mins * 60 + secs) * 1000).round();
    return totalMs > 0 ? Duration(milliseconds: totalMs) : null;
  }

  // -------------------------------------------------------------------------
  // Networking, Pooling & File Assembly Helpers
  // -------------------------------------------------------------------------

  Future<Uint8List> _fetchBytesWithRetry({
    required Dio dio,
    required Uri originUri,
    required Uri uri,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    int? byteRangeStart,
    int? byteRangeEnd,
    bool httpsOnly = false,
  }) async {
    _validateSubUri(uri, originUri, httpsOnly: httpsOnly);
    final safeHeaders = _headersForUri(headers, originUri, uri);
    Object? lastError;
    final hasRange = byteRangeStart != null && byteRangeEnd != null;
    final reqHeaders = hasRange
        ? <String, String>{
            ...safeHeaders,
            'Range': 'bytes=$byteRangeStart-$byteRangeEnd',
          }
        : safeHeaders;
    for (var attempt = 0; attempt <= maxSegmentRetries; attempt++) {
      if (cancelToken.isCancelled) {
        throw DioException(
          requestOptions: RequestOptions(path: uri.toString()),
          type: DioExceptionType.cancel,
        );
      }
      try {
        if (hasRange) {
          // Stream range requests so if an origin ignores Range and returns
          // HTTP 200 for a huge file, we only buffer [byteRangeStart..byteRangeEnd]
          // and immediately abort the stream instead of OOMing.
          final resp = await dio.get<ResponseBody>(
            uri.toString(),
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: reqHeaders,
              validateStatus: (s) => s != null && (s == 200 || s == 206),
            ),
          );
          final body = resp.data;
          if (body == null) {
            throw StateError('Empty segment response from $uri');
          }
          final wantStart = resp.statusCode == 200 ? byteRangeStart : 0;
          final wantLen = byteRangeEnd - byteRangeStart + 1;
          final wantEndExclusive = wantStart + wantLen;
          final builder = BytesBuilder(copy: false);
          var seen = 0;
          final completer = Completer<Uint8List>();
          late StreamSubscription<Uint8List> sub;
          sub = body.stream.listen(
            (chunk) {
              if (completer.isCompleted) return;
              final chunkStart = seen;
              final chunkEnd = seen + chunk.length;
              seen = chunkEnd;
              if (chunkEnd > wantStart && chunkStart < wantEndExclusive) {
                final sliceStart =
                    chunkStart < wantStart ? wantStart - chunkStart : 0;
                final sliceEnd = chunkEnd > wantEndExclusive
                    ? wantEndExclusive - chunkStart
                    : chunk.length;
                builder.add(chunk.sublist(sliceStart, sliceEnd));
              }
              if (seen >= wantEndExclusive) {
                unawaited(sub.cancel());
                completer.complete(builder.takeBytes());
              }
            },
            onError: (Object err, StackTrace st) {
              if (!completer.isCompleted) completer.completeError(err, st);
            },
            onDone: () {
              if (!completer.isCompleted) completer.complete(builder.takeBytes());
            },
            cancelOnError: true,
          );
          final bytes = await completer.future;
          if (bytes.isEmpty) {
            throw StateError('Empty segment response from $uri');
          }
          return bytes;
        }
        final resp = await dio.get<List<int>>(
          uri.toString(),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.bytes,
            headers: reqHeaders,
            validateStatus: (s) => s != null && (s == 200 || s == 206),
          ),
        );
        final data = resp.data;
        if (data == null || data.isEmpty) {
          throw StateError('Empty segment response from $uri');
        }
        return Uint8List.fromList(data);
      } catch (e) {
        if (cancelToken.isCancelled) rethrow;
        lastError = e;
        if (attempt < maxSegmentRetries) {
          await Future<void>.delayed(
            Duration(milliseconds: 300 * (1 << attempt)),
          );
        }
      }
    }
    throw lastError ?? StateError('Failed to fetch segment $uri');
  }

  Future<void> _runConcurrentPool({
    required int itemCount,
    required int workers,
    required CancelToken cancelToken,
    required Future<void> Function(int index) task,
  }) async {
    var nextIndex = 0;
    Object? firstError;
    StackTrace? firstStack;

    Future<void> worker() async {
      while (true) {
        if (firstError != null || cancelToken.isCancelled) return;
        final current = nextIndex++;
        if (current >= itemCount) return;
        try {
          await task(current);
        } catch (e, st) {
          firstError ??= e;
          firstStack ??= st;
          return;
        }
      }
    }

    final count = math.max(1, math.min(workers, itemCount));
    await Future.wait(List.generate(count, (_) => worker()));
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack ?? StackTrace.current);
    }
  }

  Future<void> _concatenateFiles(List<String> inputs, String outputPath) async {
    final outFile = File(outputPath);
    final sink = outFile.openWrite();
    try {
      for (final path in inputs) {
        final f = File(path);
        if (!await f.exists()) {
          throw FileSystemException('Missing HLS/DASH segment during merge', path);
        }
        final len = await f.length();
        if (len <= 0) {
          throw FileSystemException('Empty HLS/DASH segment during merge', path);
        }
        await sink.addStream(f.openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<void> _finalizeSingleStream({
    required String inputPath,
    required String outputPath,
    required bool isFragmentedMp4,
  }) async {
    await _ensureParentDir(outputPath);
    var remuxed = false;
    if (enableFfmpegRemux && outputPath.toLowerCase().endsWith('.mp4')) {
      try {
        final args = <String>[
          '-y',
          '-i',
          inputPath,
          '-c',
          'copy',
          if (!isFragmentedMp4) ...['-bsf:a', 'aac_adtstoasc'],
          '-movflags',
          '+faststart',
          outputPath,
        ];
        final session = await FFmpegKit.executeWithArguments(args);
        final rc = await session.getReturnCode();
        remuxed = ReturnCode.isSuccess(rc) && await File(outputPath).exists();
      } catch (e) {
        _log.warning('FFmpeg remux unavailable/failed, using raw output: $e');
      }
    }
    if (!remuxed) {
      await _copyOrReplace(inputPath, outputPath);
    }
  }

  Future<void> _writeFileAtomic(File dest, Uint8List bytes) async {
    final tmp = File('${dest.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(dest.path);
  }

  Future<void> _ensureParentDir(String filePath) async {
    final dir = Directory(p.dirname(filePath));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  }

  Future<void> _copyOrReplace(String sourcePath, String destPath) async {
    final tempDest = File('$destPath.tmp');
    if (await tempDest.exists()) {
      await tempDest.delete();
    }
    try {
      await File(sourcePath).rename(tempDest.path);
    } catch (_) {
      await File(sourcePath).copy(tempDest.path);
    }
    await tempDest.rename(destPath);
  }
}

class _ProgressTracker {
  _ProgressTracker({
    required this.totalItems,
    required this.onProgress,
  }) : _startTime = DateTime.now();

  final int totalItems;
  final ValueChangedProgress onProgress;
  final DateTime _startTime;

  int completedItems = 0;
  int downloadedBytes = 0;

  void markItemDone(int bytes) {
    completedItems++;
    downloadedBytes += bytes;
    final elapsedSecs =
        math.max(0.1, DateTime.now().difference(_startTime).inMilliseconds / 1000.0);
    final speed = downloadedBytes / elapsedSecs;
    final avgPerItem = completedItems > 0 ? downloadedBytes / completedItems : 0.0;
    final estimatedTotal =
        math.max(downloadedBytes, (avgPerItem * totalItems).round());
    final remainingBytes = math.max(0, estimatedTotal - downloadedBytes);
    final eta = speed > 0 ? (remainingBytes / speed).round() : null;

    onProgress(DownloadProgress(
      downloadedBytes: downloadedBytes,
      fileSize: estimatedTotal,
      speed: speed,
      eta: eta,
      statusMessage: 'Downloading segment $completedItems/$totalItems',
      totalChunks: totalItems,
      completedChunks: completedItems,
      supportsResume: true,
    ));
  }
}
