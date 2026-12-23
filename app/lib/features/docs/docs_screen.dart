import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import '../board/board_docs.dart';
import '../board/board_state.dart';
import 'comments_panel.dart';
import 'doc_editor.dart';
import 'doc_list.dart';
import 'docs_models.dart';
import 'docs_state.dart';

/// Docs: the list of docs on the left, the open doc in the middle and its
/// comments on the right.
class DocsScreen extends ConsumerWidget {
  const DocsScreen({super.key});

  static const _list = 260.0, _panel = 300.0, _minPage = 440.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final docs = ref.watch(docsProvider).value ?? const <Doc>[];
    final folders = ref.watch(docFoldersProvider).value ?? const <DocFolder>[];
    final picked = ref.watch(selectedDocProvider);
    final doc = docs.firstWhereOrNull((d) => d.id == picked) ?? docsInListOrder(docs, folders).firstOrNull;

    final boardId = ref.watch(selectedBoardProvider);
    final board = boardId == null ? null : ref.watch(boardProvider(boardId));

    return LayoutBuilder(
      builder: (context, box) {
        if (board != null) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(width: _list, child: DocList(selectedId: null)),
              const Hairline(vertical: true),
              Expanded(child: BoardPage(board: board)),
            ],
          );
        }
        final wide = box.maxWidth >= _list + 1 + _minPage + _panel + 8;
        final open = doc != null && (ref.watch(docCommentsOpenProvider) ?? wide);
        void toggle() => ref.set(docCommentsOpenProvider, !open);

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: _list, child: DocList(selectedId: doc?.id)),
            const Hairline(vertical: true),
            Expanded(
              child: doc == null
                  ? _NoDoc(loading: ref.watch(docsProvider).isLoading)
                  : Stack(
                      children: [
                        Positioned.fill(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: DocEditor(key: ValueKey(doc.id), doc: doc, commentsOpen: open, onToggleComments: toggle),
                              ),
                              AnimatedSize(
                                duration: const Duration(milliseconds: 280),
                                curve: WMotion.easeOut,
                                alignment: Alignment.centerLeft,
                                child: wide && open
                                    ? SizedBox(
                                        width: _panel + 8,
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                                          child: DocCommentsPanel(doc: doc, onClose: toggle),
                                        ),
                                      ).animate().fadeIn(duration: const Duration(milliseconds: 90))
                                    : const SizedBox(width: 0),
                              ),
                            ],
                          ),
                        ),
                        if (!wide && open)
                          Positioned(
                            top: 8,
                            right: 8,
                            bottom: 8,
                            width: _panel,
                            child: DocCommentsPanel(doc: doc, onClose: toggle, floating: true)
                                .animate()
                                .fadeIn(duration: const Duration(milliseconds: 90))
                                .moveX(begin: 14, end: 0, duration: WMotion.open, curve: WMotion.easeOut),
                          ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _NoDoc extends ConsumerWidget {
  const _NoDoc({required this.loading});
  final bool loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    return Column(
      children: [
        const DragToMoveArea(child: SizedBox(height: 52, width: double.infinity)),
        Expanded(
          child: loading
              ? const SizedBox.shrink()
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const GlyphTile(icon: WIcons.fileText, size: 44),
                        const SizedBox(height: 14),
                        Text('No docs yet', style: t.title),
                        const SizedBox(height: 4),
                        Text('Write plans and notes here. A new doc is private until you share it.', textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
                        const SizedBox(height: 16),
                        WButton(
                          label: 'New doc',
                          icon: WIcons.squarePen,
                          primary: true,
                          height: 30,
                          onTap: () async {
                            final made = await ref.read(docsRepositoryProvider).createDoc();
                            ref.set(selectedDocProvider, made.id);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
