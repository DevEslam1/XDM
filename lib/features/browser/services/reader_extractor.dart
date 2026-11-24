import 'dart:convert';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';

class ReaderArticle {
  final String title;
  final String content;
  final String url;
  final String domain;
  final String? author;
  final String? publishedDate;
  final String? textContent;
  final List<Map<String, String>> images;
  final int wordCount;
  final int readingTime;
  final String? textDirection;

  const ReaderArticle({
    required this.title,
    required this.content,
    required this.url,
    required this.domain,
    this.author,
    this.publishedDate,
    this.textContent,
    this.images = const [],
    this.wordCount = 0,
    this.readingTime = 0,
    this.textDirection,
  });

  ReaderArticle copyWith({
    String? title,
    String? content,
    String? url,
    String? domain,
    String? author,
    String? publishedDate,
    String? textContent,
    List<Map<String, String>>? images,
    int? wordCount,
    int? readingTime,
    String? textDirection,
  }) {
    return ReaderArticle(
      title: title ?? this.title,
      content: content ?? this.content,
      url: url ?? this.url,
      domain: domain ?? this.domain,
      author: author ?? this.author,
      publishedDate: publishedDate ?? this.publishedDate,
      textContent: textContent ?? this.textContent,
      images: images ?? this.images,
      wordCount: wordCount ?? this.wordCount,
      readingTime: readingTime ?? this.readingTime,
      textDirection: textDirection ?? this.textDirection,
    );
  }
}

/// Extractor service responsible for JavaScript injection and raw DOM parsing
/// to construct a [ReaderArticle].
class ReaderExtractor {
  static final _log = Logger('reader_extractor');

  static const String extractJs = '''
(function() {
  if (!document.body) return JSON.stringify(null);
  var bodyHtml = document.body.innerHTML || '';
  if (bodyHtml.length > 500000) {
    bodyHtml = bodyHtml.substring(0, 500000);
  }
  var doc = document.createElement('div');
  doc.innerHTML = bodyHtml;

  var removeSelectors = [
    'script', 'style', 'noscript', 'template', 'svg', 'math',
    'nav', 'footer', 'header', 'aside', 'form', 'dialog',
    '.sidebar', '.nav', '.navbar', '.footer', '.header', '.ad',
    '.ads', '.advertisement', '[role="navigation"]',
    '[role="banner"]', '[role="complementary"]', '[aria-hidden="true"]',
    '.social-share', '.comments', '#comments', '.cookie-banner',
    '.related-articles', '.newsletter', '.popup', '.modal', 'iframe'
  ];

  removeSelectors.forEach(function(sel) {
    try {
      doc.querySelectorAll(sel).forEach(function(el) { el.remove(); });
    } catch (e) {}
  });

  function resolveAbsUrl(raw) {
    if (!raw || typeof raw !== 'string') return '';
    var trimmed = raw.trim();
    if (!trimmed) return '';
    if (trimmed.indexOf('javascript:') === 0 || trimmed.indexOf('vbscript:') === 0) return '';
    try {
      return new URL(trimmed, window.location.href).href;
    } catch (e) {
      return trimmed;
    }
  }

  var semanticCandidates = [
    doc.querySelector('article'),
    doc.querySelector('[itemprop="articleBody"]'),
    doc.querySelector('.post-content'),
    doc.querySelector('.article-body'),
    doc.querySelector('.article-content'),
    doc.querySelector('.entry-content'),
    doc.querySelector('.story-body'),
    doc.querySelector('[role="main"]'),
    doc.querySelector('main'),
    doc.querySelector('#content')
  ];

  var content = null;
  for (var i = 0; i < semanticCandidates.length; i++) {
    var candidate = semanticCandidates[i];
    if (candidate && candidate.textContent && candidate.textContent.trim().length > 120) {
      content = candidate;
      break;
    }
  }

  // Fallback to generic body ONLY if it genuinely looks like prose/article content
  // (sufficient paragraphs, word length, and low navigation link density).
  if (!content) {
    var paragraphs = doc.querySelectorAll('p');
    var pTextLen = 0;
    for (var p = 0; p < paragraphs.length; p++) {
      pTextLen += (paragraphs[p].textContent || '').trim().length;
    }
    var totalLen = (doc.textContent || '').trim().length;
    var linkLen = 0;
    var links = doc.querySelectorAll('a');
    for (var l = 0; l < links.length; l++) {
      linkLen += (links[l].textContent || '').trim().length;
    }
    var linkDensity = totalLen > 0 ? (linkLen / totalLen) : 1;
    if (paragraphs.length >= 2 && pTextLen >= 220 && linkDensity < 0.55) {
      content = doc;
    }
  }

  if (!content) return JSON.stringify(null);

  // Preserve lazy-loaded images (data-src, data-lazy-src, data-original, etc.)
  // and resolve relative image/link URLs so they render properly in data: URI Reader Mode.
  var lazyAttrs = ['data-src', 'data-lazy-src', 'data-original', 'data-actualsrc', 'data-hi-res-src', 'data-url'];
  content.querySelectorAll('img').forEach(function(img) {
    var rawSrc = img.getAttribute('src') || '';
    var isPlaceholder = !rawSrc || rawSrc.indexOf('data:') === 0 || rawSrc.indexOf('blob:') === 0 || rawSrc.indexOf('1x1') !== -1 || rawSrc.indexOf('placeholder') !== -1;
    if (isPlaceholder) {
      for (var k = 0; k < lazyAttrs.length; k++) {
        var candidateSrc = img.getAttribute(lazyAttrs[k]);
        if (candidateSrc && candidateSrc.trim() && candidateSrc.indexOf('data:') !== 0) {
          rawSrc = candidateSrc.trim();
          break;
        }
      }
    }
    var lazySrcset = img.getAttribute('data-srcset') || img.getAttribute('data-lazy-srcset');
    if (lazySrcset && !img.getAttribute('srcset')) {
      img.setAttribute('srcset', lazySrcset);
    }
    if (rawSrc && rawSrc.indexOf('data:') !== 0) {
      var absImg = resolveAbsUrl(rawSrc);
      if (absImg) {
        img.setAttribute('src', absImg);
      }
    }
    img.removeAttribute('loading');
    img.removeAttribute('srcset');
  });

  content.querySelectorAll('a[href]').forEach(function(a) {
    var rawHref = a.getAttribute('href') || '';
    if (rawHref && rawHref.charAt(0) !== '#') {
      var absHref = resolveAbsUrl(rawHref);
      if (absHref) {
        a.setAttribute('href', absHref);
      } else {
        a.setAttribute('href', '#');
      }
    }
  });

  var h1 = document.querySelector('article h1') || document.querySelector('h1');
  var title = h1 ? h1.textContent : null;
  if (!title || !title.trim()) {
    var ogTitle = document.querySelector('meta[property="og:title"]');
    title = ogTitle ? ogTitle.getAttribute('content') : document.title;
  }

  var authorEl = document.querySelector('[rel="author"], [itemprop="author"], .author-name, .byline');
  var author = authorEl ? authorEl.textContent : null;
  if (!author || !author.trim()) {
    var authorMeta = document.querySelector('meta[name="author"], meta[property="article:author"]');
    author = authorMeta ? authorMeta.getAttribute('content') : null;
  }

  var timeEl = document.querySelector('time[datetime]') || document.querySelector('time');
  var publishedDate = timeEl ? (timeEl.getAttribute('datetime') || timeEl.textContent) : null;
  if (!publishedDate || !publishedDate.trim()) {
    var pubMeta = document.querySelector('meta[property="article:published_time"], meta[name="pubdate"], meta[name="date"]');
    publishedDate = pubMeta ? pubMeta.getAttribute('content') : null;
  }

  var images = Array.prototype.slice.call(content.querySelectorAll('img'))
    .map(function(img) { return { src: img.getAttribute('src') || img.src || '', alt: img.alt || '' }; })
    .filter(function(img) { return img.src && img.src.indexOf('data:') !== 0; });

  var fullText = content.textContent ? content.textContent.trim() : '';
  if (fullText.length < 80) return JSON.stringify(null);

  var textContent = fullText.substring(0, 5000);
  var words = fullText.split(/\\s+/).filter(Boolean).length;
  var readingTime = Math.max(1, Math.ceil(words / 200));
  var docDir = (document.documentElement && document.documentElement.getAttribute('dir')) ||
               (document.body && document.body.getAttribute('dir')) ||
               'auto';

  return JSON.stringify({
    title: title ? title.trim() : 'Untitled',
    author: author ? author.trim() : null,
    publishedDate: publishedDate ? publishedDate.trim() : null,
    content: content.innerHTML,
    textContent: textContent,
    images: images,
    wordCount: words,
    readingTime: readingTime,
    textDirection: docDir,
    url: window.location.href,
    domain: window.location.hostname
  });
})();
''';

  static dynamic _unwrapJsonResult(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    final str = raw.toString().trim();
    if (str.isEmpty || str == 'null') return null;
    final decoded = jsonDecode(str);
    if (decoded == null) return null;
    if (decoded is String) {
      if (decoded.trim().isEmpty || decoded.trim() == 'null') return null;
      return jsonDecode(decoded);
    }
    return decoded;
  }

  static Future<ReaderArticle?> extract(
    InAppWebViewController controller,
  ) async {
    try {
      final result = await controller
          .evaluateJavascript(source: extractJs)
          .timeout(const Duration(seconds: 10))
          .catchError((_) => null);
      final unwrapped = _unwrapJsonResult(result);
      if (unwrapped is! Map) return null;
      final data = Map<String, dynamic>.from(unwrapped);

      final rawImages = data['images'] as List<dynamic>? ?? [];
      final parsedImages = rawImages
          .whereType<Map>()
          .map((m) => {
                'src': m['src']?.toString() ?? '',
                'alt': m['alt']?.toString() ?? '',
              })
          .toList();

      return ReaderArticle(
        title: data['title'] as String? ?? 'Untitled',
        content: data['content'] as String? ?? '',
        url: data['url'] as String? ?? '',
        domain: data['domain'] as String? ?? '',
        author: data['author'] as String?,
        publishedDate: data['publishedDate'] as String?,
        textContent: data['textContent'] as String?,
        images: parsedImages,
        wordCount: (data['wordCount'] as num?)?.toInt() ?? 0,
        readingTime: (data['readingTime'] as num?)?.toInt() ?? 0,
        textDirection: data['textDirection'] as String?,
      );
    } catch (e, st) {
      _log.warning('[ReaderExtractor] Extraction failed', e, st);
      return null;
    }
  }
}
