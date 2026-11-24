import 'package:drift/drift.dart' as drift;
import '../../../../features/browser/models/bookmark.dart';
import '../app_database.dart';

class BookmarkRepository {
  final AppDatabase _db;

  BookmarkRepository(this._db);

  static String _escapeLike(String input) {
    return input
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  BookmarksCompanion _bookmarkToCompanion(Bookmark bm) {
    return BookmarksCompanion.insert(
      id: bm.id,
      title: bm.title,
      url: bm.url,
      folder: drift.Value(bm.folder),
      createdAt: bm.createdAt.millisecondsSinceEpoch,
    );
  }

  Bookmark _rowToBookmark(DbBookmark row) {
    return Bookmark.fromMap({
      'id': row.id,
      'title': row.title,
      'url': row.url,
      'folder': row.folder,
      'createdAt': row.createdAt,
    });
  }

  Future<List<Bookmark>> loadBookmarks({String? searchQuery}) async {
    final query = _db.select(_db.bookmarks);
    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      final term = '%${_escapeLike(searchQuery.trim().toLowerCase())}%';
      query.where((t) =>
          t.title.lower().like(term, escapeChar: r'\') |
          t.url.lower().like(term, escapeChar: r'\') |
          t.folder.lower().like(term, escapeChar: r'\'));
    }
    final rows = await (query
          ..orderBy([(t) => drift.OrderingTerm.desc(t.createdAt)]))
        .get();
    return rows.map(_rowToBookmark).toList();
  }

  Future<List<Bookmark>> searchBookmarks(String query, {int limit = 3}) async {
    if (query.trim().isEmpty || limit <= 0) return [];
    final term = '%${_escapeLike(query.trim().toLowerCase())}%';
    final q = _db.select(_db.bookmarks)
      ..where((t) =>
          t.title.lower().like(term, escapeChar: r'\') |
          t.url.lower().like(term, escapeChar: r'\'))
      ..orderBy([(t) => drift.OrderingTerm.desc(t.createdAt)])
      ..limit(limit);
    final rows = await q.get();
    return rows.map(_rowToBookmark).toList();
  }

  Future<void> saveBookmark(Bookmark bookmark) async {
    final trimmedUrl = bookmark.url.trim();
    if (trimmedUrl.isEmpty) return;
    final lowerUrl = trimmedUrl.toLowerCase();
    if (lowerUrl.startsWith('javascript:') ||
        lowerUrl.startsWith('vbscript:') ||
        lowerUrl.startsWith('data:text/html')) {
      return;
    }

    final normalizedBookmark = trimmedUrl == bookmark.url
        ? bookmark
        : bookmark.copyWith(url: trimmedUrl);

    await _db.transaction(() async {
      final existingByUrl = await (_db.select(_db.bookmarks)
            ..where((t) => t.url.equals(normalizedBookmark.url))
            ..limit(1))
          .getSingleOrNull();
      if (existingByUrl != null) {
        await (_db.update(_db.bookmarks)
              ..where((t) => t.id.equals(existingByUrl.id)))
            .write(BookmarksCompanion(
          title: drift.Value(normalizedBookmark.title),
          url: drift.Value(normalizedBookmark.url),
          folder: drift.Value(normalizedBookmark.folder),
          createdAt: drift.Value(existingByUrl.createdAt),
        ));
        return;
      }

      final existingById = await (_db.select(_db.bookmarks)
            ..where((t) => t.id.equals(normalizedBookmark.id))
            ..limit(1))
          .getSingleOrNull();
      if (existingById != null) {
        final uniqueBookmark = Bookmark(
          id: '${normalizedBookmark.id}_${DateTime.now().microsecondsSinceEpoch}',
          title: normalizedBookmark.title,
          url: normalizedBookmark.url,
          folder: normalizedBookmark.folder,
          createdAt: normalizedBookmark.createdAt,
        );
        await _db.into(_db.bookmarks).insert(
              _bookmarkToCompanion(uniqueBookmark),
              mode: drift.InsertMode.insertOrReplace,
            );
        return;
      }

      await _db.into(_db.bookmarks).insert(
            _bookmarkToCompanion(normalizedBookmark),
            mode: drift.InsertMode.insertOrReplace,
          );
    });
  }

  Future<void> deleteBookmark(String id) {
    return (_db.delete(_db.bookmarks)..where((t) => t.id.equals(id))).go();
  }

  Future<void> clearBookmarks() {
    return _db.delete(_db.bookmarks).go();
  }
}
