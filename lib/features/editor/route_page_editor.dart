import 'dart:typed_data';

import 'package:go_router/go_router.dart';

import '../scan/scan_flow.dart';
import 'page_editor_screen.dart';

/// [PageEditor] that shows [PageEditorScreen] for each page in turn.
/// [pageCount] is read lazily because it's only known after capture.
class RoutePageEditor implements PageEditor {
  RoutePageEditor(this._router, {required int Function() pageCount})
    : _pageCount = pageCount;

  final GoRouter _router;
  final int Function() _pageCount;
  int _index = 0;

  @override
  Future<Uint8List?> edit(Uint8List image) => _router.push<Uint8List>(
    '/edit',
    extra: EditorArgs(
      image: image,
      pageNumber: ++_index,
      pageCount: _pageCount(),
    ),
  );
}

/// Records how many pages a capture returned, for "Page 2 of 5".
class CountingCapture implements PageCapture {
  CountingCapture(this._inner);

  final PageCapture _inner;
  int count = 0;

  @override
  Future<List<Uint8List>?> capture() async {
    final pages = await _inner.capture();
    count = pages?.length ?? 0;
    return pages;
  }
}
