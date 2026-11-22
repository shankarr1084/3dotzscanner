import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/imaging/image_ops.dart';
import '../core/logging/safe_logger.dart';
import '../core/util/ids.dart';
import 'db/app_database.dart';
import 'document_repository.dart';
import 'annotations.dart';
import 'ocr_text.dart';

class DocumentSummary {
  const DocumentSummary({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.pageCount,
    required this.coverThumbnailId,
    this.matchSnippet,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int pageCount;
  final String? coverThumbnailId;

  /// When searching: an excerpt of matching page text, if the match came
  /// from recognised text rather than the title.
  final String? matchSnippet;
}

enum OcrStatus { pending, done, failed }

class PageInfo {
  const PageInfo({
    required this.id,
    required this.position,
    required this.thumbnailId,
    this.ocrStatus = OcrStatus.pending,
    this.annotations = const [],
  });

  final String id;
  final int position;
  final String? thumbnailId;
  final OcrStatus ocrStatus;
  final List<Annotation> annotations;
}

class DocumentDetail {
  const DocumentDetail({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.pages,
    required this.tags,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<PageInfo> pages;
  final List<String> tags;
}

/// Documents = encrypted page blobs ([DocumentRepository]) + the encrypted
/// index ([AppDatabase]). Every blob this class creates is referenced from
/// the index; [sweepOrphans] removes blobs left behind by a crash.
class DocumentStore {
  DocumentStore({
    required AppDatabase db,
    required DocumentRepository blobs,
    ImageOps imageOps = const ImageOps(),
    DateTime Function()? clock,
  }) : _db = db,
       _blobs = blobs,
       _ops = imageOps,
       _now = clock ?? DateTime.now;

  final AppDatabase _db;
  final DocumentRepository _blobs;
  final ImageOps _ops;
  final DateTime Function() _now;

  static const maxTitleLength = 200;
  static const maxTagLength = 40;

  // ---- queries -------------------------------------------------------------

  /// Newest first. [query] matches titles (substring) and recognised page
  /// text (full-text, word prefixes, accent-insensitive).
  Stream<List<DocumentSummary>> watchAll({String query = ''}) {
    final q = query.trim();
    final fts = ftsQuery(q);
    final where = q.isEmpty
        ? ''
        : "WHERE d.title LIKE ? ESCAPE '\\' "
              "${fts == null ? '' : 'OR d.id IN (SELECT document_id FROM page_text WHERE page_text MATCH ?) '}";
    return _db
        .customSelect(
          'SELECT d.id, d.title, d.created_at, d.updated_at, '
          '(SELECT COUNT(*) FROM pages p WHERE p.document_id = d.id) '
          'AS page_count, '
          '(SELECT p.thumbnail_id FROM pages p WHERE p.document_id = d.id '
          'ORDER BY p.position LIMIT 1) AS cover, '
          '${fts == null ? 'NULL' : "(SELECT snippet(page_text, 0, '', '', '…', 8) FROM page_text WHERE page_text MATCH ? AND document_id = d.id LIMIT 1)"} '
          'AS snippet '
          'FROM documents d '
          '$where'
          'ORDER BY d.updated_at DESC',
          variables: [
            if (fts != null) Variable.withString(fts),
            if (q.isNotEmpty) Variable.withString('%${_escapeLike(q)}%'),
            if (fts != null) Variable.withString(fts),
          ],
          // page_text is not a drift table; saveOcr also updates `pages`, so
          // the stream refreshes when text is indexed.
          readsFrom: {_db.documents, _db.pages},
        )
        .watch()
        .map(
          (rows) => [
            for (final r in rows)
              DocumentSummary(
                id: r.read<String>('id'),
                title: r.read<String>('title'),
                createdAt: r.read<DateTime>('created_at'),
                updatedAt: r.read<DateTime>('updated_at'),
                pageCount: r.read<int>('page_count'),
                coverThumbnailId: r.readNullable<String>('cover'),
                matchSnippet: r.readNullable<String>('snippet'),
              ),
          ],
        );
  }

  /// FTS5 MATCH expression for user input: every word must match as a
  /// prefix. Each word is quoted, so FTS operators in the input (AND, NEAR,
  /// "*", ":"...) are treated as text. Null if nothing searchable remains.
  static String? ftsQuery(String input) {
    final words = input
        .split(RegExp(r'\s+'))
        .where((w) => RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(w))
        .map((w) => '"${w.replaceAll('"', '""')}"*')
        .toList();
    return words.isEmpty ? null : words.join(' ');
  }

  /// Emits null once the document is deleted.
  Stream<DocumentDetail?> watch(String id) {
    final docQuery = _db.select(_db.documents)..where((d) => d.id.equals(id));
    return docQuery.watchSingleOrNull().asyncMap((doc) async {
      if (doc == null) return null;
      final pages =
          await (_db.select(_db.pages)
                ..where((p) => p.documentId.equals(id))
                ..orderBy([(p) => OrderingTerm.asc(p.position)]))
              .get();
      final tags =
          await (_db.select(_db.tags)
                ..where((t) => t.documentId.equals(id))
                ..orderBy([(t) => OrderingTerm.asc(t.tag)]))
              .get();
      return DocumentDetail(
        id: doc.id,
        title: doc.title,
        createdAt: doc.createdAt,
        updatedAt: doc.updatedAt,
        pages: [
          for (final p in pages)
            PageInfo(
              id: p.id,
              position: p.position,
              thumbnailId: p.thumbnailId,
              ocrStatus: OcrStatus.values[p.ocrStatus.clamp(0, 2)],
              annotations: _decodeAnnotationsSafely(p.annotations),
            ),
        ],
        tags: [for (final t in tags) t.tag],
      );
    });
  }

  Future<Uint8List> readPage(String pageId) => _blobs.read(pageId);

  Future<Uint8List> readThumbnail(String thumbnailId) =>
      _blobs.read(thumbnailId);

  // ---- mutations -----------------------------------------------------------

  /// Indexes already-encrypted [pageIds] (from ScanFlow) as a new document
  /// and creates their thumbnails. Returns the document id.
  Future<String> create(List<String> pageIds, {String? title}) async {
    if (pageIds.isEmpty) throw ArgumentError.value(pageIds, 'pageIds');
    final thumbs = await _thumbnailsFor(pageIds);
    final id = newId();
    final now = _now();
    try {
      await _db.transaction(() async {
        await _db
            .into(_db.documents)
            .insert(
              DocumentsCompanion.insert(
                id: id,
                title: cleanTitle(title ?? defaultTitle(now)),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await _insertPages(id, pageIds, thumbs, startAt: 0);
      });
    } catch (_) {
      await _deleteBlobs(thumbs.whereType<String>());
      rethrow;
    }
    return id;
  }

  /// Appends [pageIds] to the end of document [id].
  Future<void> addPages(String id, List<String> pageIds) async {
    if (pageIds.isEmpty) return;
    final thumbs = await _thumbnailsFor(pageIds);
    try {
      await _db.transaction(() async {
        final maxPos = _db.pages.position.max();
        final row =
            await (_db.selectOnly(_db.pages)
                  ..addColumns([maxPos])
                  ..where(_db.pages.documentId.equals(id)))
                .getSingle();
        final start = (row.read(maxPos) ?? -1) + 1;
        await _insertPages(id, pageIds, thumbs, startAt: start);
        await _touch(id);
      });
    } catch (_) {
      await _deleteBlobs(thumbs.whereType<String>());
      rethrow;
    }
  }

  Future<void> rename(String id, String title) async {
    await (_db.update(_db.documents)..where((d) => d.id.equals(id))).write(
      DocumentsCompanion(
        title: Value(cleanTitle(title)),
        updatedAt: Value(_now()),
      ),
    );
  }

  Future<void> setTags(String id, Iterable<String> tags) async {
    final cleaned = {for (final t in tags) ?cleanTag(t)};
    await _db.transaction(() async {
      await (_db.delete(_db.tags)..where((t) => t.documentId.equals(id))).go();
      for (final t in cleaned) {
        await _db
            .into(_db.tags)
            .insert(TagsCompanion.insert(documentId: id, tag: t));
      }
      await _touch(id);
    });
  }

  /// Removes the index rows first, then the blobs. If deleting a blob fails,
  /// the orphan is collected by [sweepOrphans] at next startup.
  Future<void> delete(String id) async {
    final pages = await (_db.select(
      _db.pages,
    )..where((p) => p.documentId.equals(id))).get();
    await (_db.delete(_db.documents)..where((d) => d.id.equals(id))).go();
    await _deleteBlobs([
      for (final p in pages) ...[p.id, ?p.thumbnailId],
    ]);
  }

  /// Deletes one page. Deleting the last page deletes the document.
  Future<void> deletePage(String documentId, String pageId) async {
    final page = await (_db.select(
      _db.pages,
    )..where((p) => p.id.equals(pageId))).getSingleOrNull();
    if (page == null || page.documentId != documentId) return;
    var removedDocument = false;
    await _db.transaction(() async {
      await (_db.delete(_db.pages)..where((p) => p.id.equals(pageId))).go();
      final remaining =
          await (_db.select(_db.pages)
                ..where((p) => p.documentId.equals(documentId))
                ..orderBy([(p) => OrderingTerm.asc(p.position)]))
              .get();
      if (remaining.isEmpty) {
        await (_db.delete(
          _db.documents,
        )..where((d) => d.id.equals(documentId))).go();
        removedDocument = true;
        return;
      }
      for (var i = 0; i < remaining.length; i++) {
        if (remaining[i].position != i) {
          await (_db.update(_db.pages)
                ..where((p) => p.id.equals(remaining[i].id)))
              .write(PagesCompanion(position: Value(i)));
        }
      }
      await _touch(documentId);
    });
    await _deleteBlobs([page.id, ?page.thumbnailId]);
    if (removedDocument) SafeLogger.event('document_removed_last_page');
  }

  // ---- recognised text (iteration 4) ---------------------------------------

  /// Number of pages still waiting for OCR; emits on every change.
  Stream<int> watchPendingOcrCount() => _db
      .customSelect(
        'SELECT COUNT(*) AS n FROM pages WHERE ocr_status = 0',
        readsFrom: {_db.pages},
      )
      .watchSingle()
      .map((r) => r.read<int>('n'));

  /// Oldest pages first, so documents get indexed in the order scanned.
  Future<List<String>> pendingOcrPages({int limit = 20}) async {
    final rows =
        await (_db.select(_db.pages)
              ..where((p) => p.ocrStatus.equals(OcrStatus.pending.index))
              ..orderBy([(p) => OrderingTerm.asc(p.rowId)])
              ..limit(limit))
            .get();
    return [for (final r in rows) r.id];
  }

  /// Stores the recognised [result] for [pageId] and indexes its text. A
  /// page deleted meanwhile is ignored.
  Future<void> saveOcr(String pageId, OcrResult result) =>
      _db.transaction(() async {
        final updated =
            await (_db.update(
              _db.pages,
            )..where((p) => p.id.equals(pageId))).write(
              PagesCompanion(
                ocrStatus: Value(OcrStatus.done.index),
                ocrLines: Value(
                  jsonEncode([for (final l in result.lines) l.toJson()]),
                ),
              ),
            );
        if (updated == 0) return;
        await _db.customStatement('DELETE FROM page_text WHERE page_id = ?', [
          pageId,
        ]);
        await _db.customStatement(
          'INSERT INTO page_text (body, page_id, document_id) '
          'SELECT ?, id, document_id FROM pages WHERE id = ?',
          [result.text, pageId],
        );
      });

  Future<void> markOcrFailed(String pageId) =>
      (_db.update(_db.pages)..where((p) => p.id.equals(pageId))).write(
        PagesCompanion(ocrStatus: Value(OcrStatus.failed.index)),
      );

  /// Recognised text of a page in reading order; null if not (yet) known.
  Future<String?> readPageText(String pageId) async {
    final row = await _db
        .customSelect(
          'SELECT body FROM page_text WHERE page_id = ?',
          variables: [Variable.withString(pageId)],
        )
        .getSingleOrNull();
    return row?.read<String>('body');
  }

  /// Recognised lines with positions; null if not (yet) recognised.
  Future<List<OcrLine>?> readOcrLines(String pageId) async {
    final row = await (_db.select(
      _db.pages,
    )..where((p) => p.id.equals(pageId))).getSingleOrNull();
    final json = row?.ocrLines;
    if (json == null) return null;
    return [
      for (final m in (jsonDecode(json) as List<Object?>))
        OcrLine.fromJson((m! as Map<Object?, Object?>).cast<String, Object?>()),
    ];
  }

  // ---- backup / restore ------------------------------------------------------

  /// Everything needed to rebuild the index elsewhere, as JSON-able maps.
  /// Blob ids refer to the blobs that BackupService writes alongside.
  Future<List<Map<String, Object?>>> backupManifest() async {
    final docs = await _db.select(_db.documents).get();
    final out = <Map<String, Object?>>[];
    for (final d in docs) {
      final pages = await _pagesOf(d.id);
      final tags = await (_db.select(
        _db.tags,
      )..where((t) => t.documentId.equals(d.id))).get();
      out.add({
        'id': d.id,
        'title': d.title,
        'createdAt': d.createdAt.millisecondsSinceEpoch,
        'updatedAt': d.updatedAt.millisecondsSinceEpoch,
        'tags': [for (final t in tags) t.tag],
        'pages': [
          for (final p in pages)
            {
              'id': p.id,
              'position': p.position,
              'thumbnailId': p.thumbnailId,
              'ocrStatus': p.ocrStatus,
              'ocrLines': p.ocrLines,
              'annotations': p.annotations,
              'text': await readPageText(p.id),
            },
        ],
      });
    }
    return out;
  }

  Future<Set<String>> documentIds() async => {
    for (final d in await _db.select(_db.documents).get()) d.id,
  };

  /// Inserts documents from a backup manifest. [blobIds] maps backup blob
  /// ids to the ids the blobs got when re-encrypted on this device; pages
  /// whose image is missing are skipped. Documents that already exist are
  /// skipped. Returns the number of documents added.
  Future<int> restoreDocuments(
    List<Map<String, Object?>> docs,
    Map<String, String> blobIds,
  ) => _db.transaction(() async {
    final existing = await documentIds();
    var added = 0;
    for (final d in docs) {
      final id = d['id']! as String;
      if (!isValidId(id) || existing.contains(id)) continue;
      final pages =
          [
            for (final p
                in (d['pages']! as List<Object?>).cast<Map<String, Object?>>())
              if (blobIds[p['id']] != null) p,
          ]..sort(
            (a, b) => (a['position']! as int).compareTo(b['position']! as int),
          );
      if (pages.isEmpty) continue;
      await _db
          .into(_db.documents)
          .insert(
            DocumentsCompanion.insert(
              id: id,
              title: cleanTitle(d['title']! as String),
              createdAt: DateTime.fromMillisecondsSinceEpoch(
                d['createdAt']! as int,
              ),
              updatedAt: DateTime.fromMillisecondsSinceEpoch(
                d['updatedAt']! as int,
              ),
            ),
          );
      for (final t in (d['tags']! as List<Object?>).cast<String>()) {
        final tag = cleanTag(t);
        if (tag == null) continue;
        await _db
            .into(_db.tags)
            .insertOnConflictUpdate(
              TagsCompanion.insert(documentId: id, tag: tag),
            );
      }
      for (final (i, p) in pages.indexed) {
        final pageId = blobIds[p['id']]!;
        final status = (p['ocrStatus'] as int? ?? 0).clamp(0, 2);
        final text = p['text'] as String?;
        await _db
            .into(_db.pages)
            .insert(
              PagesCompanion.insert(
                id: pageId,
                documentId: id,
                position: i,
                thumbnailId: Value(blobIds[p['thumbnailId']]),
                // Re-run OCR if the text didn't make it into the backup.
                ocrStatus: Value(
                  status == OcrStatus.done.index && text == null ? 0 : status,
                ),
                ocrLines: Value(p['ocrLines'] as String?),
                annotations: Value(p['annotations'] as String?),
              ),
            );
        if (text != null && status == OcrStatus.done.index) {
          await _db.customStatement(
            'INSERT INTO page_text (body, page_id, document_id) VALUES (?, ?, ?)',
            [text, pageId, id],
          );
        }
      }
      added++;
    }
    return added;
  });

  // ---- annotations (ink, text, signatures) --------------------------------

  /// Replaces the annotations of [pageId]. If [thumbnail] is given (the page
  /// rendered with its annotations), it replaces the page's thumbnail; the
  /// old thumbnail blob is deleted only after the index points at the new one.
  Future<void> saveAnnotations(
    String pageId,
    List<Annotation> annotations, {
    Uint8List? thumbnail,
  }) async {
    final newThumb = thumbnail == null ? null : await _blobs.save(thumbnail);
    String? oldThumb;
    try {
      await _db.transaction(() async {
        final page = await (_db.select(
          _db.pages,
        )..where((p) => p.id.equals(pageId))).getSingleOrNull();
        if (page == null) throw StateError('page deleted');
        oldThumb = page.thumbnailId;
        await (_db.update(_db.pages)..where((p) => p.id.equals(pageId))).write(
          PagesCompanion(
            annotations: Value(
              annotations.isEmpty ? null : encodeAnnotations(annotations),
            ),
            thumbnailId: newThumb == null
                ? const Value.absent()
                : Value(newThumb),
          ),
        );
        await _touch(page.documentId);
      });
    } catch (_) {
      if (newThumb != null) await _deleteBlobs([newThumb]);
      rethrow;
    }
    if (newThumb != null && oldThumb != null) await _deleteBlobs([oldThumb!]);
  }

  /// A corrupt annotation entry must not make the document unopenable.
  static List<Annotation> _decodeAnnotationsSafely(String? json) {
    try {
      return decodeAnnotations(json);
    } on Object catch (e) {
      SafeLogger.event('annotations_unreadable', errorType: e);
      return const [];
    }
  }

  /// Sets the page order of document [id]. [orderedPageIds] must contain
  /// exactly the document's pages.
  Future<void> reorderPages(String id, List<String> orderedPageIds) =>
      _db.transaction(() async {
        final current = await _pagesOf(id);
        if (current.length != orderedPageIds.length ||
            !current.map((p) => p.id).toSet().containsAll(orderedPageIds)) {
          throw ArgumentError.value(orderedPageIds, 'orderedPageIds');
        }
        await _setPositions(orderedPageIds);
        await _touch(id);
      });

  /// Appends every page of [sourceId] to [targetId] and removes the source
  /// document (its tags are dropped). Page blobs are moved, not copied.
  Future<void> merge({required String targetId, required String sourceId}) {
    if (targetId == sourceId) throw ArgumentError.value(sourceId, 'sourceId');
    return _db.transaction(() async {
      final target = await _pagesOf(targetId);
      final source = await _pagesOf(sourceId);
      final ordered = [...target.map((p) => p.id), ...source.map((p) => p.id)];
      for (final p in source) {
        await (_db.update(_db.pages)..where((r) => r.id.equals(p.id))).write(
          PagesCompanion(documentId: Value(targetId)),
        );
      }
      await (_db.delete(
        _db.documents,
      )..where((d) => d.id.equals(sourceId))).go();
      await _setPositions(ordered);
      await _touch(targetId);
    });
  }

  /// Moves [pageIds] (kept in their current order) out of document [id] into
  /// a new document and returns its id. If no pages remain, the original
  /// document is removed.
  Future<String> extractPages(
    String id,
    List<String> pageIds, {
    String? title,
  }) async {
    if (pageIds.isEmpty) throw ArgumentError.value(pageIds, 'pageIds');
    final newDocId = newId();
    final now = _now();
    await _db.transaction(() async {
      final pages = await _pagesOf(id);
      final selected = pageIds.toSet();
      if (!pages.map((p) => p.id).toSet().containsAll(selected)) {
        throw ArgumentError.value(pageIds, 'pageIds');
      }
      final source = await (_db.select(
        _db.documents,
      )..where((d) => d.id.equals(id))).getSingle();
      await _db
          .into(_db.documents)
          .insert(
            DocumentsCompanion.insert(
              id: newDocId,
              title: cleanTitle(title ?? '${source.title} (part)'),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final moved = [
        for (final p in pages)
          if (selected.contains(p.id)) p.id,
      ];
      final kept = [
        for (final p in pages)
          if (!selected.contains(p.id)) p.id,
      ];
      for (final pageId in moved) {
        await (_db.update(_db.pages)..where((r) => r.id.equals(pageId))).write(
          PagesCompanion(documentId: Value(newDocId)),
        );
      }
      await _setPositions(moved);
      if (kept.isEmpty) {
        await (_db.delete(_db.documents)..where((d) => d.id.equals(id))).go();
      } else {
        await _setPositions(kept);
        await _touch(id);
      }
    });
    return newDocId;
  }

  /// Deletes blobs that no index row references: pages saved by a scan that
  /// was interrupted before indexing, or blobs whose delete failed. Call only
  /// at startup, when no scan can be in flight.
  Future<int> sweepOrphans() async {
    final referenced = <String>{};
    for (final p in await _db.select(_db.pages).get()) {
      referenced.addAll([p.id, ?p.thumbnailId]);
    }
    var removed = 0;
    for (final id in await _blobs.listIds()) {
      if (!referenced.contains(id)) {
        await _blobs.delete(id);
        removed++;
      }
    }
    if (removed > 0) SafeLogger.event('orphan_blobs_removed');
    return removed;
  }

  // ---- helpers -------------------------------------------------------------

  static String defaultTitle(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Scan ${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  static String cleanTitle(String title) {
    var t = title.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ').trim();
    if (t.isEmpty) t = 'Untitled';
    return t.length > maxTitleLength ? t.substring(0, maxTitleLength) : t;
  }

  static String? cleanTag(String tag) {
    final t = tag.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
    if (t.isEmpty) return null;
    return (t.length > maxTagLength ? t.substring(0, maxTagLength) : t)
        .toLowerCase();
  }

  static String _escapeLike(String s) =>
      s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  /// One thumbnail blob per page; null where the page can't be decoded.
  Future<List<String?>> _thumbnailsFor(List<String> pageIds) async {
    final out = <String?>[];
    for (final pageId in pageIds) {
      try {
        final page = await _blobs.read(pageId);
        out.add(await _blobs.save(await _ops.thumbnail(page)));
      } on ImageDecodeException {
        out.add(null);
      }
    }
    return out;
  }

  Future<void> _insertPages(
    String documentId,
    List<String> pageIds,
    List<String?> thumbs, {
    required int startAt,
  }) async {
    for (var i = 0; i < pageIds.length; i++) {
      await _db
          .into(_db.pages)
          .insert(
            PagesCompanion.insert(
              id: pageIds[i],
              documentId: documentId,
              position: startAt + i,
              thumbnailId: Value(thumbs[i]),
            ),
          );
    }
  }

  Future<List<PageRow>> _pagesOf(String documentId) =>
      (_db.select(_db.pages)
            ..where((p) => p.documentId.equals(documentId))
            ..orderBy([(p) => OrderingTerm.asc(p.position)]))
          .get();

  /// Positions 0..n-1 in the given order.
  Future<void> _setPositions(List<String> orderedPageIds) async {
    for (var i = 0; i < orderedPageIds.length; i++) {
      await (_db.update(_db.pages)
            ..where((p) => p.id.equals(orderedPageIds[i])))
          .write(PagesCompanion(position: Value(i)));
    }
  }

  Future<void> _touch(String id) =>
      (_db.update(_db.documents)..where((d) => d.id.equals(id))).write(
        DocumentsCompanion(updatedAt: Value(_now())),
      );

  Future<void> _deleteBlobs(Iterable<String> ids) async {
    for (final id in ids) {
      try {
        await _blobs.delete(id);
      } on Exception catch (e) {
        SafeLogger.event('blob_delete_failed', errorType: e);
      }
    }
  }
}
