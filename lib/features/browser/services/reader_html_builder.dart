import 'html_sanitizer.dart';
import 'reader_extractor.dart';

/// Composes the HTML document structure and typography styles for Reader Mode.
class ReaderHtmlBuilder {
  static String _normalizeDir(String? rawDir) {
    final lower = (rawDir ?? '').trim().toLowerCase();
    if (lower == 'rtl' || lower == 'ltr') return lower;
    return 'auto';
  }

  static String build({
    required ReaderArticle article,
    required double fontSize,
    required String theme,
    required String fontFamily,
    String? sanitizedContent,
  }) {
    String bg = '#ffffff';
    String fg = '#1a1a1a';
    String linkColor = '#2563eb';
    String borderColor = '#e5e7eb';
    String codeBg = '#f3f4f6';
    String quoteBorder = '#3B82F6';

    if (theme == 'dark') {
      bg = '#1a1a2e';
      fg = '#e0e0e0';
      linkColor = '#60a5fa';
      borderColor = '#33334d';
      codeBg = '#252542';
      quoteBorder = '#60a5fa';
    } else if (theme == 'sepia') {
      bg = '#f4ecd8';
      fg = '#5b4636';
      linkColor = '#1d4ed8';
      borderColor = '#dfd3b8';
      codeBg = '#ebe0c5';
      quoteBorder = '#8b5e3c';
    } else if (theme == 'amoled' || theme == 'black') {
      bg = '#000000';
      fg = '#e5e5e5';
      linkColor = '#60a5fa';
      borderColor = '#262626';
      codeBg = '#141414';
      quoteBorder = '#60a5fa';
    }

    final safeFontSize = fontSize.clamp(12.0, 36.0);
    final font = fontFamily == 'serif'
        ? "'Georgia', serif"
        : fontFamily == 'mono'
            ? "'JetBrains Mono', monospace"
            : "'Inter', sans-serif";

    final contentHtml =
        sanitizedContent ?? HtmlSanitizer.sanitize(article.content);
    final dir = _normalizeDir(article.textDirection);

    final metaParts = <String>[];
    if (article.domain.trim().isNotEmpty) {
      metaParts.add(
          '<span>${HtmlSanitizer.escapeHtml(article.domain.trim())}</span>');
    }
    if (article.author != null && article.author!.trim().isNotEmpty) {
      metaParts.add(
          '<span>${HtmlSanitizer.escapeHtml(article.author!.trim())}</span>');
    }
    if (article.publishedDate != null &&
        article.publishedDate!.trim().isNotEmpty) {
      metaParts.add(
          '<span>${HtmlSanitizer.escapeHtml(article.publishedDate!.trim())}</span>');
    }
    if (article.readingTime > 0) {
      metaParts.add('<span>${article.readingTime} min read</span>');
    }

    return '''
<!DOCTYPE html>
<html dir="$dir">
<head>
  <meta charset="utf-8">
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http: data:; style-src 'unsafe-inline'; media-src https: http:; base-uri 'none'; form-action 'none'; frame-ancestors 'none';">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=3.0, user-scalable=yes">
  <title>${HtmlSanitizer.escapeHtml(article.title)}</title>
  <style>
    * { box-sizing: border-box; }
    body {
      background: $bg;
      color: $fg;
      font-family: $font;
      font-size: ${safeFontSize}px;
      line-height: 1.8;
      padding: 20px 20px 64px;
      max-width: 700px;
      margin: 0 auto;
      word-wrap: break-word;
      overflow-wrap: break-word;
      text-align: start;
      -webkit-font-smoothing: antialiased;
    }
    h1, h2, h3, h4, p, li, blockquote, figcaption {
      unicode-bidi: plaintext;
    }
    img, video {
      max-width: 100%;
      height: auto;
      border-radius: 8px;
      display: block;
      margin: 1.2em auto;
    }
    figure {
      margin: 1.5em 0;
    }
    figcaption {
      font-size: 0.85em;
      opacity: 0.75;
      text-align: center;
      margin-top: 6px;
    }
    a {
      color: $linkColor;
      text-decoration: underline;
      text-underline-offset: 2px;
    }
    h1, h2, h3, h4 {
      font-family: 'Space Grotesk', system-ui, sans-serif;
      line-height: 1.3;
      margin-top: 1.4em;
      margin-bottom: 0.6em;
    }
    h1 { margin-top: 0; font-size: 1.65em; }
    p { margin: 0 0 1.2em; }
    blockquote {
      margin: 1.4em 0;
      padding: 0.6em 1.1em;
      border-inline-start: 4px solid $quoteBorder;
      background: $codeBg;
      border-radius: 6px;
    }
    pre, code {
      font-family: 'JetBrains Mono', 'Courier New', monospace;
      background: $codeBg;
      border-radius: 6px;
    }
    code {
      padding: 0.15em 0.4em;
      font-size: 0.9em;
    }
    pre {
      padding: 14px;
      overflow-x: auto;
      direction: ltr;
      text-align: left;
    }
    pre code {
      padding: 0;
      background: transparent;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      margin: 1.2em 0;
      display: block;
      overflow-x: auto;
    }
    th, td {
      border: 1px solid $borderColor;
      padding: 8px 10px;
      text-align: start;
    }
    hr {
      border: 0;
      border-top: 1px solid $borderColor;
      margin: 1.8em 0;
    }
    .xdm-reader-header {
      border-bottom: 1px solid $borderColor;
      padding-bottom: 14px;
      margin-bottom: 24px;
    }
    .xdm-reader-meta {
      font-size: 0.85em;
      opacity: 0.75;
      margin-top: 6px;
      line-height: 1.5;
    }
  </style>
</head>
<body dir="$dir">
  <header class="xdm-reader-header" dir="$dir">
    <h1 dir="auto">${HtmlSanitizer.escapeHtml(article.title)}</h1>
    ${metaParts.isNotEmpty ? '<div class="xdm-reader-meta">${metaParts.join(' • ')}</div>' : ''}
  </header>
  <article class="xdm-reader-content" dir="$dir">
    $contentHtml
  </article>
</body>
</html>
''';
  }
}
