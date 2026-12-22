import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';

/// Compact torrent piece-map strip (64–256 cells) rendered via [CustomPainter].
///
/// Repaints in isolation through a [ValueListenable] so parent widgets never
/// rebuild on progress ticks. Wrapped in [RepaintBoundary] and
/// [ExcludeSemantics] for zero-jank scrolling and clean accessibility trees.
class TorrentPieceMapStrip extends StatefulWidget {
  /// Per-chunk or per-piece ratios (`0.0..1.0`). When empty, [fallbackProgress]
  /// is projected across 64 cells.
  final List<double> chunks;

  /// Overall progress (`0.0..1.0`) used when [chunks] is empty.
  final double fallbackProgress;

  /// Active fill color (typically resolved via `DmxSemantics.statusColor`).
  final Color color;

  /// Whether the current surface is dark.
  final bool isDark;

  /// Strip height in logical pixels.
  final double height;

  const TorrentPieceMapStrip({
    super.key,
    required this.chunks,
    required this.fallbackProgress,
    required this.color,
    required this.isDark,
    this.height = 6.0,
  });

  /// Normalizes raw [chunks] into a fixed-length cell vector clamped to 64–256 cells.
  static List<double> normalizeCells(
    List<double> chunks, {
    double fallbackProgress = 0.0,
    int minCells = 64,
    int maxCells = 256,
  }) {
    final safeFallback = (fallbackProgress.isNaN || fallbackProgress.isInfinite)
        ? 0.0
        : fallbackProgress.clamp(0.0, 1.0);
    if (chunks.isEmpty) {
      final filled = (safeFallback * minCells).floor();
      final remainder = (safeFallback * minCells) - filled;
      return List<double>.generate(minCells, (i) {
        if (i < filled) return 1.0;
        if (i == filled) return remainder.clamp(0.0, 1.0);
        return 0.0;
      });
    }

    final targetCount = chunks.length.clamp(minCells, maxCells);
    if (chunks.length == targetCount) {
      return chunks
          .map((v) => (v.isNaN || v.isInfinite) ? 0.0 : v.clamp(0.0, 1.0))
          .toList(growable: false);
    }

    // Resample (upsample or downsample) into [minCells..maxCells] cells.
    return List<double>.generate(targetCount, (i) {
      if (chunks.length < targetCount) {
        final srcIdx = ((i * chunks.length) / targetCount)
            .floor()
            .clamp(0, chunks.length - 1);
        final v = chunks[srcIdx];
        return (v.isNaN || v.isInfinite) ? 0.0 : v.clamp(0.0, 1.0);
      } else {
        final start = ((i * chunks.length) / targetCount).floor();
        final end = math.max(
          start + 1,
          (((i + 1) * chunks.length) / targetCount).floor(),
        );
        var sum = 0.0;
        var count = 0;
        for (var j = start; j < end && j < chunks.length; j++) {
          final v = chunks[j];
          if (!v.isNaN && !v.isInfinite) {
            sum += v.clamp(0.0, 1.0);
            count++;
          }
        }
        return count > 0 ? (sum / count).clamp(0.0, 1.0) : 0.0;
      }
    }, growable: false);
  }

  @override
  State<TorrentPieceMapStrip> createState() => _TorrentPieceMapStripState();
}

class _TorrentPieceMapStripState extends State<TorrentPieceMapStrip> {
  late final ValueNotifier<List<double>> _cellsNotifier;

  @override
  void initState() {
    super.initState();
    _cellsNotifier = ValueNotifier<List<double>>(
      TorrentPieceMapStrip.normalizeCells(
        widget.chunks,
        fallbackProgress: widget.fallbackProgress,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant TorrentPieceMapStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fallbackProgress == widget.fallbackProgress &&
        listEquals(oldWidget.chunks, widget.chunks)) {
      return;
    }
    final next = TorrentPieceMapStrip.normalizeCells(
      widget.chunks,
      fallbackProgress: widget.fallbackProgress,
    );
    if (!listEquals(_cellsNotifier.value, next)) {
      _cellsNotifier.value = next;
    }
  }

  @override
  void dispose() {
    _cellsNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: CustomPaint(
            painter: TorrentPieceMapPainter(
              cells: _cellsNotifier,
              color: widget.color,
              isDark: widget.isDark,
            ),
          ),
        ),
      ),
    );
  }
}

/// Repaint-only painter driven by [cells] [ValueListenable].
class TorrentPieceMapPainter extends CustomPainter {
  final ValueListenable<List<double>> cells;
  final Color color;
  final bool isDark;

  TorrentPieceMapPainter({
    required this.cells,
    required this.color,
    required this.isDark,
  }) : super(repaint: cells);

  @override
  void paint(Canvas canvas, Size size) {
    final values = cells.value;
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;

    final count = values.length;
    final gap = count > 128 ? 0.5 : 1.0;
    final totalGap = gap * (count - 1);
    final cellWidth = math.max(0.5, (size.width - totalGap) / count);
    final radius = Radius.circular((size.height / 3).clamp(0.5, 2.0));

    final emptyPaint = Paint()
      ..color =
          AppTheme.textPrimaryOf(isDark).withValues(alpha: isDark ? 0.08 : 0.07)
      ..style = PaintingStyle.fill;
    final fullPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final partialPaint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < count; i++) {
      final left = i * (cellWidth + gap);
      final rect = Rect.fromLTWH(left, 0, cellWidth, size.height);
      final rrect = RRect.fromRectAndRadius(rect, radius);
      final v = values[i].clamp(0.0, 1.0);
      if (v >= 0.999) {
        canvas.drawRRect(rrect, fullPaint);
      } else if (v <= 0.001) {
        canvas.drawRRect(rrect, emptyPaint);
      } else {
        canvas.drawRRect(rrect, emptyPaint);
        partialPaint.color = color.withValues(alpha: 0.28 + 0.62 * v);
        canvas.drawRRect(rrect, partialPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant TorrentPieceMapPainter oldDelegate) {
    return oldDelegate.cells != cells ||
        oldDelegate.color != color ||
        oldDelegate.isDark != isDark;
  }
}
