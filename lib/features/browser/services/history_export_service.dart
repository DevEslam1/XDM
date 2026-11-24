import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'html_sanitizer.dart';

/// Clean service for exporting and sharing surfing and download history files
/// in JSON, CSV, and HTML formats with strict escaping and incognito filtering.
class HistoryExportService {
  static final HistoryExportService instance = HistoryExportService._();
  HistoryExportService._();

  static String _sanitizeExportFilename(String raw, String defaultName) {
    final base = p.basename(raw.trim());
    final cleaned = base
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '')
        .trim();
    return cleaned.isEmpty ? defaultName : cleaned;
  }

  /// Filters out incognito, blank, or internal pseudo-scheme entries.
  static List<Map<String, dynamic>> sanitizeExportItems(
    List<Map<String, dynamic>> items,
  ) {
    final safe = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item['isIncognito'] == true) continue;
      final url = (item['url']?.toString() ?? '').trim();
      if (url.isEmpty || url == 'about:blank') continue;
      final lower = url.toLowerCase();
      if (lower.startsWith('javascript:') ||
          lower.startsWith('vbscript:') ||
          lower.startsWith('data:')) {
        continue;
      }
      final copy = Map<String, dynamic>.from(item)..remove('isIncognito');
      safe.add(copy);
    }
    return safe;
  }

  /// Formats [items] as indented JSON.
  static String formatJson(List<Map<String, dynamic>> items) {
    final safeItems = sanitizeExportItems(items);
    return const JsonEncoder.withIndent('  ').convert(safeItems);
  }

  /// Escapes a single CSV cell per RFC 4180 and neutralizes spreadsheet
  /// formula injection (`=`, `+`, `-`, `@`, `\t`, `\r`).
  static String escapeCsvField(Object? raw) {
    if (raw == null) return '';
    var text = raw.toString();
    if (text.isEmpty) return '';

    // Defend against CSV formula injection in Excel / Google Sheets / LibreOffice
    final first = text[0];
    if (first == '=' ||
        first == '+' ||
        first == '-' ||
        first == '@' ||
        first == '\t' ||
        first == '\r') {
      text = "'$text";
    }

    final needsQuotes = text.contains(',') ||
        text.contains('"') ||
        text.contains('\n') ||
        text.contains('\r');
    if (needsQuotes) {
      return '"${text.replaceAll('"', '""')}"';
    }
    return text;
  }

  /// Formats [items] as RFC 4180 CSV with formula-injection protection.
  static String formatCsv(List<Map<String, dynamic>> items) {
    final safeItems = sanitizeExportItems(items);
    const columns = [
      'title',
      'url',
      'visitedAt',
      'visitCount',
      'fileName',
      'fileSize',
      'status'
    ];
    final activeColumns = safeItems.isEmpty
        ? const ['title', 'url', 'visitedAt']
        : columns
            .where((col) => safeItems.any((row) => row.containsKey(col)))
            .toList();
    final effectiveCols = activeColumns.isEmpty
        ? const ['title', 'url', 'visitedAt']
        : activeColumns;

    final buffer = StringBuffer();
    buffer.writeln(effectiveCols.map(escapeCsvField).join(','));
    for (final row in safeItems) {
      buffer.writeln(
        effectiveCols.map((col) => escapeCsvField(row[col])).join(','),
      );
    }
    return buffer.toString();
  }

  /// Formats [items] as a standalone, XSS-safe HTML document.
  static String formatHtml(
    List<Map<String, dynamic>> items, {
    String documentTitle = 'DMX Browser History',
  }) {
    final safeItems = sanitizeExportItems(items);
    final escapedDocTitle = HtmlSanitizer.escapeHtml(documentTitle);
    final rowsBuffer = StringBuffer();

    for (final item in safeItems) {
      final rawUrl = (item['url']?.toString() ?? '').trim();
      final uri = Uri.tryParse(rawUrl);
      final isSafeHttp = uri != null &&
          (uri.scheme.toLowerCase() == 'http' ||
              uri.scheme.toLowerCase() == 'https');
      final safeHref = isSafeHttp ? HtmlSanitizer.escapeHtml(rawUrl) : '#';
      final rawTitle =
          (item['title']?.toString() ?? item['fileName']?.toString() ?? rawUrl)
              .trim();
      final safeTitle = HtmlSanitizer.escapeHtml(
        rawTitle.isEmpty ? rawUrl : rawTitle,
      );
      final safeUrlText = HtmlSanitizer.escapeHtml(rawUrl);
      final rawTime =
          item['visitedAt'] ?? item['timestamp'] ?? item['createdAt'] ?? '';
      final safeTime = HtmlSanitizer.escapeHtml(rawTime.toString());

      rowsBuffer.writeln(
        '      <tr>'
        '<td><a href="$safeHref" rel="noopener noreferrer">$safeTitle</a></td>'
        '<td><code>$safeUrlText</code></td>'
        '<td>$safeTime</td>'
        '</tr>',
      );
    }

    return '''<!DOCTYPE html>
<html lang="en" dir="auto">
<head>
  <meta charset="utf-8">
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';">
  <title>$escapedDocTitle</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; margin: 24px; color: #1a1a1a; }
    table { width: 100%; border-collapse: collapse; }
    th, td { border: 1px solid #e5e7eb; padding: 8px 12px; text-align: start; word-break: break-word; }
    th { background: #f9fafb; }
    a { color: #2563eb; text-decoration: none; }
    a:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <h1>$escapedDocTitle</h1>
  <table>
    <thead>
      <tr><th>Title</th><th>URL</th><th>Visited</th></tr>
    </thead>
    <tbody>
${rowsBuffer.toString()}    </tbody>
  </table>
</body>
</html>
''';
  }

  /// Encodes [items] as formatted JSON and saves to the app's temporary cache directory.
  Future<File> exportToJson(
      List<Map<String, dynamic>> items, String filename) async {
    final jsonStr = formatJson(items);
    final tempDir = await getTemporaryDirectory();
    final safeName = _sanitizeExportFilename(filename, 'xdm_history.json');
    final file = File(p.join(tempDir.path, safeName));
    await file.writeAsString(jsonStr, flush: true);
    return file;
  }

  /// Encodes [items] as RFC 4180 CSV and saves to the app's temporary cache directory.
  Future<File> exportToCsv(
      List<Map<String, dynamic>> items, String filename) async {
    final csvStr = formatCsv(items);
    final tempDir = await getTemporaryDirectory();
    final safeName = _sanitizeExportFilename(filename, 'xdm_history.csv');
    final file = File(p.join(tempDir.path, safeName));
    await file.writeAsString(csvStr, flush: true);
    return file;
  }

  /// Encodes [items] as escaped HTML and saves to the app's temporary cache directory.
  Future<File> exportToHtml(
    List<Map<String, dynamic>> items,
    String filename, {
    String documentTitle = 'DMX Browser History',
  }) async {
    final htmlStr = formatHtml(items, documentTitle: documentTitle);
    final tempDir = await getTemporaryDirectory();
    final safeName = _sanitizeExportFilename(filename, 'xdm_history.html');
    final file = File(p.join(tempDir.path, safeName));
    await file.writeAsString(htmlStr, flush: true);
    return file;
  }

  /// Triggers system share sheet for the given export [file].
  Future<void> shareHistoryFile(File file, String subject) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: subject,
      ),
    );
  }
}
