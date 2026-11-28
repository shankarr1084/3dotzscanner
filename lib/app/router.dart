import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/util/ids.dart';
import '../features/annotate/annotate_screen.dart';
import '../features/documents/document_detail_screen.dart';
import '../features/documents/documents_screen.dart';
import '../features/documents/page_viewer_screen.dart';
import '../features/documents/reorder_pages_screen.dart';
import '../features/documents/trash_screen.dart';
import '../features/editor/page_editor_screen.dart';
import '../features/settings/settings_screen.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const DocumentsScreen(),
        routes: [
          GoRoute(
            path: 'doc/:id',
            redirect: (context, state) =>
                isValidId(state.pathParameters['id']!) ? null : '/',
            builder: (context, state) =>
                DocumentDetailScreen(documentId: state.pathParameters['id']!),
            routes: [
              GoRoute(
                path: 'reorder',
                builder: (context, state) =>
                    ReorderPagesScreen(documentId: state.pathParameters['id']!),
              ),
              GoRoute(
                path: 'page/:index',
                builder: (context, state) => PageViewerScreen(
                  documentId: state.pathParameters['id']!,
                  initialIndex:
                      int.tryParse(state.pathParameters['index']!) ?? 0,
                ),
                routes: [
                  GoRoute(
                    path: 'annotate',
                    builder: (context, state) => AnnotateScreen(
                      documentId: state.pathParameters['id']!,
                      pageIndex:
                          int.tryParse(state.pathParameters['index']!) ?? 0,
                    ),
                  ),
                ],
              ),
            ],
          ),
          GoRoute(
            path: 'trash',
            builder: (context, state) => const TrashScreen(),
          ),
          GoRoute(
            path: 'settings',
            builder: (context, state) => const SettingsScreen(),
          ),
        ],
      ),
      GoRoute(
        path: '/edit',
        // Editor input is in-memory page bytes; there's nothing to restore
        // from a URL, so without them go home.
        redirect: (context, state) => state.extra is EditorArgs ? null : '/',
        builder: (context, state) =>
            PageEditorScreen(args: state.extra! as EditorArgs),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
