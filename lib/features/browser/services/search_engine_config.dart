/// Centralized search engine definitions — single source of truth.
/// Consumed by navigation, the URL bar suggestions and the home dashboard.
class SearchEngineConfig {
  final String name;
  final String searchUrlPrefix;

  const SearchEngineConfig({
    required this.name,
    required this.searchUrlPrefix,
  });

  static const List<SearchEngineConfig> engines = [
    SearchEngineConfig(
        name: 'Google', searchUrlPrefix: 'https://google.com/search?q='),
    SearchEngineConfig(
        name: 'DuckDuckGo', searchUrlPrefix: 'https://duckduckgo.com/?q='),
    SearchEngineConfig(
        name: 'Bing', searchUrlPrefix: 'https://www.bing.com/search?q='),
    SearchEngineConfig(
        name: 'Yahoo', searchUrlPrefix: 'https://search.yahoo.com/search?p='),
    SearchEngineConfig(
        name: 'Ecosia', searchUrlPrefix: 'https://www.ecosia.org/search?q='),
    SearchEngineConfig(
        name: 'Brave', searchUrlPrefix: 'https://search.brave.com/search?q='),
    SearchEngineConfig(
        name: 'Startpage',
        searchUrlPrefix: 'https://www.startpage.com/sp/search?query='),
  ];

  /// Finds a configured engine by [engineName] (case-insensitive), or `null` if unknown.
  static SearchEngineConfig? tryFind(String engineName) {
    final normalized = engineName.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final engine in engines) {
      if (engine.name.toLowerCase() == normalized) return engine;
    }
    return null;
  }

  /// Returns the search URL prefix for [engineName], falling back to Google.
  static String prefixFor(String engineName) {
    return (tryFind(engineName) ?? engines.first).searchUrlPrefix;
  }

  /// Builds a properly query-encoded search URL for [query] on [engineName].
  /// Uses [Uri.encodeQueryComponent] so `+`, `&`, `=`, `#`, `%`, and UTF-8
  /// characters are safely encoded inside the query parameter.
  static String buildSearchUrl(String engineName, String query) {
    final prefix = prefixFor(engineName);
    return '$prefix${Uri.encodeQueryComponent(query.trim())}';
  }

  /// Returns true if [engineName] is a recognized engine.
  static bool isValid(String engineName) {
    return tryFind(engineName) != null;
  }
}
