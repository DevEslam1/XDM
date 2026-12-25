import 'dart:io';

import 'package:dmx/core/services/torrent/libtorrent_native_impl.dart';
import 'package:dmx/core/services/torrent_resume_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LibtorrentNativeImpl native;

  setUp(() {
    native = LibtorrentNativeImpl();
  });

  tearDown(() async {
    await native.dispose();
  });

  group('LibtorrentNativeImpl metadata', () {
    test('reports the libtorrent_dart 1.2.1 (2.0.11) bridge', () {
      expect(native.bridgeDiagnostics, isNotNull);
      expect(native.bridgeDiagnostics, contains('libtorrent_dart 1.2.1'));
      expect(native.isBridgeCompatible, isTrue);
      expect(native.capabilities.resumeData, isTrue);
      expect(native.capabilities.fileProgress, isTrue);
      expect(native.capabilities.filePriorities, isTrue);
      expect(native.capabilities.trackers, isTrue);
      expect(native.capabilities.createTorrent, isTrue);
      expect(native.capabilities.webSeeds, isTrue);
      expect(native.capabilities.proxy, isTrue);
      expect(native.capabilities.ipFilter, isFalse);
      expect(native.capabilities.ssl, isFalse);
      expect(native.forceRecheckSupported, isTrue);
    });

    test('reports initialization state and version', () {
      if (!native.isInitialized) {
        expect(native.libraryVersion, 'unknown');
      } else {
        expect(native.libraryVersion, isNotEmpty);
      }
    });

    test('exposes broadcast alert and status streams', () {
      expect(native.alertStream.isBroadcast, isTrue);
      expect(native.statusStream.isBroadcast, isTrue);
    });
  });

  group('LibtorrentNativeImpl unsupported surface', () {
    test('per-file progress and peers are unavailable', () async {
      expect(native.getFileProgress(1), isEmpty);
      expect(await native.getPeers(1), isEmpty);
    });

    test('resume data is unavailable', () async {
      expect(await native.saveResumeData(1), isNull);
      expect(native.loadResumeData(1, const [1, 2]), isFalse);
    });

    test('trackers and web seeds are unavailable', () {
      expect(native.getTrackers(1), isEmpty);
      native.addTracker(1, 'udp://t');
      native.removeTracker(1, 'udp://t');
      native.announceNow(1);
      expect(native.getWebSeeds(1), isEmpty);
      native.addWebSeed(1, 'https://s');
      native.removeWebSeed(1, 'https://s');
    });

    test('torrent creation and ip filter loading are unavailable', () async {
      expect(
        await native.createTorrent(
          sourcePath: '/a',
          outputPath: '/b',
          trackers: const [],
        ),
        isNull,
      );
      expect(await native.loadIpFilter('/f'), isFalse);
    });

    test('session toggles are no-ops', () async {
      native.setSequentialDownload(1, true);
      native.setSuperSeeding(1, true);
      native.setPieceDeadline(1, 0, 100);
      await native.setProxy(host: 'h', port: 1, type: 0);
      await native.setSslCertificate(certPath: '/c', privateKeyPath: '/k');
    });

    test('negative torrent ids short-circuit', () async {
      native.removeTorrent(-1);
      await native.pauseTorrent(-1);
      await native.resumeTorrent(-1);
      native.recheckTorrent(-1);
    });
  });

  group('LibtorrentNativeImpl dispose', () {
    test('closes its streams and can be called twice', () async {
      await native.dispose();
      expect(await native.alertStream.isEmpty, isTrue);
      expect(await native.statusStream.isEmpty, isTrue);
    });
  });

  group('FIX(17): getPieces decoding and needsRecheckAfterResume', () {
    test('decodes libtorrent_dart 1.2.0 per-piece 0/1 byte arrays', () {
      final raw = Uint8List.fromList([1, 0, 1, 1, 0, 0, 1, 0, 1, 0]);
      final decoded = LibtorrentNativeImpl.decodePiecesAvailability(
        raw,
        expectedNumPieces: 10,
      );
      expect(decoded.numPieces, 10);
      expect(decoded.piecesDone, 5);
      expect(
        decoded.pieces,
        [true, false, true, true, false, false, true, false, true, false],
      );
    });

    test('unpacks packed MSB-first bitfields for aligned and unaligned counts',
        () {
      // 8 pieces: 0xA5 = 1010_0101 -> [T, F, T, F, F, T, F, T] (4 done)
      final aligned = LibtorrentNativeImpl.decodePiecesAvailability(
        Uint8List.fromList([0xA5]),
        expectedNumPieces: 8,
      );
      expect(aligned.numPieces, 8);
      expect(aligned.piecesDone, 4);
      expect(
        aligned.pieces,
        [true, false, true, false, false, true, false, true],
      );

      // 10 pieces: 0xB2 (1011_0010), 0x8F (1000_1111 -> only top 2 bits used: T, F)
      final unaligned = LibtorrentNativeImpl.decodePiecesAvailability(
        Uint8List.fromList([0xB2, 0x8F]),
        expectedNumPieces: 10,
      );
      expect(unaligned.numPieces, 10);
      expect(unaligned.piecesDone, 5);
      expect(
        unaligned.pieces,
        [true, false, true, true, false, false, true, false, true, false],
      );
    });

    test('handles empty piece buffer while preserving expectedNumPieces', () {
      final empty = LibtorrentNativeImpl.decodePiecesAvailability(
        Uint8List(0),
        expectedNumPieces: 12,
      );
      expect(empty.pieces, isEmpty);
      expect(empty.piecesDone, 0);
      expect(empty.numPieces, 12);
    });

    test('needsRecheckAfterResume validates against decoded bitfield counts',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('dmx_recheck_bitfield_');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      const sourceUrl =
          'magnet:?xt=urn:btih:1717171717171717171717171717171717171717';
      final decoded = LibtorrentNativeImpl.decodePiecesAvailability(
        Uint8List.fromList([0xB2, 0x80]),
        expectedNumPieces: 10,
      );
      expect(decoded.piecesDone, 5);

      await TorrentResumeStore.saveAndWait(
        torrentId: 901,
        sourceUrl: sourceUrl,
        fetchResumeData: () => Uint8List.fromList([9, 8, 7]),
        pieceBitfield: decoded.pieces,
        piecesTotal: decoded.numPieces,
        piecesDone: decoded.piecesDone,
      );

      expect(
        await TorrentResumeStore.needsRecheckAfterResume(
          sourceUrl,
          decoded.piecesDone,
        ),
        isFalse,
      );
      expect(
        await TorrentResumeStore.needsRecheckAfterResume(
          sourceUrl,
          decoded.piecesDone - 1,
        ),
        isTrue,
      );

      // Also verify fallback derivation from bitfield when explicit counts are omitted.
      const sourceUrlDerived =
          'magnet:?xt=urn:btih:1818181818181818181818181818181818181818';
      await TorrentResumeStore.saveAndWait(
        torrentId: 902,
        sourceUrl: sourceUrlDerived,
        fetchResumeData: () => Uint8List.fromList([4, 5, 6]),
        pieceBitfield: decoded.pieces,
      );
      expect(
        await TorrentResumeStore.needsRecheckAfterResume(sourceUrlDerived, 5),
        isFalse,
      );
      expect(
        await TorrentResumeStore.needsRecheckAfterResume(sourceUrlDerived, 4),
        isTrue,
      );
    });
  });
}
