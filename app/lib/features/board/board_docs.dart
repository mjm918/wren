import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../contacts/kit.dart';
import '../docs/doc_list.dart' show askText;
import '../docs/docs_state.dart' show docTimeLabel;
import '../sharing/share_sheet.dart';
import 'board_models.dart';
import 'board_state.dart';
import 'board_view.dart';

// Mind maps in Docs: their rows in the list and the page that shows one.

/// Makes a mind map and opens it.
Future<void> newBoard(WidgetRef ref) async {
  final made = await ref.read(boardRepositoryProvider).createBoard();
  if (ref.context.mounted) openBoardInDocs(ref, made.id);
}

Future<void> renameBoard(BuildContext context, WidgetRef ref, Board board) async {
  final repo = ref.read(boardRepositoryProvider);
  final out = await askText(
    context,
    title: 'Rename mind map',
    confirm: 'Save',
    fields: [(label: 'Name', value: board.title, hint: 'Untitled mind map')],
  );
  if (out != null) await repo.renameBoard(board.id, out[0]);
}

Future<void> deleteBoard(BuildContext context, WidgetRef ref, Board board) async {
  final repo = ref.read(boardRepositoryProvider);
  final ok = await confirmWSheet(
    context,
    title: 'Delete "${board.shownTitle}"?',
    note: 'The mind map and everything on it go away for everyone. This cannot be undone.',
    confirmLabel: 'Delete',
    danger: true,
  );
  if (!ok) return;
  if (context.mounted && ref.read(selectedBoardProvider) == board.id) ref.set(selectedBoardProvider, null);
  await repo.deleteBoard(board.id);
}

void boardMenu(BuildContext context, WidgetRef ref, Board board, Rect anchor, {bool alignRight = false}) {
  final canShare = ref.read(shareSheetSharingProvider) != null;
  showWMenu(
    context,
    anchor: anchor,
    alignRight: alignRight,
    width: 230,
    items: [
      WMenuItem(label: 'Rename…', icon: WIcons.pencil, onTap: () => renameBoard(context, ref, board)),
      WMenuItem(
        label: 'Share with people…',
        icon: WIcons.userPlus,
        hint: canShare ? null : 'Sharing needs your team\'s server',
        onTap: canShare ? () => showShareSheet(context, kind: BoardKinds.board, id: board.id, title: board.shownTitle) : null,
      ),
      const WMenuItem.divider(),
      WMenuItem(label: 'Delete…', icon: WIcons.trash, danger: true, onTap: () => deleteBoard(context, ref, board)),
    ],
  );
}

/// The line over the mind maps, with the button to make one.
class BoardsHeader extends ConsumerWidget {
  const BoardsHeader({super.key, this.first = false});
  final bool first;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, first ? 8 : 14, 12, 5),
      child: SizedBox(
        height: 18,
        child: Row(
          children: [
            Icon(WIcons.mindMap, size: 12, color: t.t2),
            const SizedBox(width: 5),
            Expanded(
              child: Semantics(
                container: true,
                header: true,
                child: Text('Mind maps', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
              ),
            ),
            Tooltip(
              message: 'New mind map',
              waitDuration: const Duration(milliseconds: 600),
              child: Pressable(
                onTap: () => newBoard(ref),
                radius: 5,
                label: 'New mind map',
                builder: (context, s) => Container(
                  width: 20,
                  height: 18,
                  decoration: BoxDecoration(color: s.hovered ? t.f3 : t.f1, borderRadius: BorderRadius.circular(5)),
                  child: Icon(WIcons.plus, size: 11, color: s.hovered ? t.tx : t.t2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One mind map in the list.
class BoardRow extends StatelessWidget {
  const BoardRow({super.key, required this.board, required this.now, required this.selected, required this.onTap, required this.onMenu});
  final Board board;
  final DateTime now;
  final bool selected;
  final VoidCallback onTap;
  final void Function(Rect anchor) onMenu;

  @override
  Widget build(BuildContext context) {
    final t = context.wt, second = selected ? const Color(0xD6FFFFFF) : t.t2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 1),
      child: GestureDetector(
        onSecondaryTapUp: (d) => onMenu(d.globalPosition & Size.zero),
        child: Pressable(
          onTap: onTap,
          radius: 11,
          selected: selected,
          label: board.shownTitle,
          builder: (context, s) => AnimatedContainer(
            duration: WMotion.fast,
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: selected ? t.accent : (s.hovered ? t.f1 : Colors.transparent),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 18,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          board.shownTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodyStrong.copyWith(height: 1.3, color: selected ? Colors.white : t.tx),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (s.hovered)
                        Builder(
                          builder: (anchor) => Pressable(
                            onTap: () => onMenu(globalRectOf(anchor)),
                            radius: 5,
                            label: 'Menu for ${board.shownTitle}',
                            builder: (context, m) => Container(
                              width: 22,
                              height: 18,
                              decoration: BoxDecoration(
                                color: m.hovered ? (selected ? const Color(0x38FFFFFF) : t.f3) : Colors.transparent,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Icon(WIcons.ellipsis, size: 14, color: second),
                            ),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(docTimeLabel(board.updatedAt, now), style: t.caption.copyWith(color: second)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  switch (board.things) {
                    0 => 'Nothing on it yet',
                    1 => '1 thing on it',
                    _ => '${board.things} things on it',
                  },
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small.copyWith(color: second),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A mind map with its title and Share button, in Docs.
class BoardPage extends ConsumerWidget {
  const BoardPage({super.key, required this.board});
  final Board board;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt, canShare = ref.watch(shareSheetSharingProvider) != null;
    return Column(
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(board.shownTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title.copyWith(height: 1.2)),
                        const SizedBox(height: 1),
                        Row(
                          children: [
                            Icon(WIcons.lock, size: 10, color: t.t2),
                            const SizedBox(width: 4),
                            Flexible(child: Text('Mind map, encrypted', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Builder(
                    builder: (anchor) => WIconButton(
                      icon: WIcons.ellipsis,
                      label: 'More',
                      onTap: () => boardMenu(context, ref, board, globalRectOf(anchor), alignRight: true),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: canShare ? 'Choose who can see and change it' : 'Sharing needs your team\'s server',
                    child: WButton(
                      label: 'Share',
                      icon: WIcons.userPlus,
                      primary: true,
                      height: 28,
                      onTap: canShare ? () => showShareSheet(context, kind: BoardKinds.board, id: board.id, title: board.shownTitle) : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Hairline(),
        Expanded(child: BoardView(key: ValueKey(board.id), boardId: board.id, autofocus: true)),
      ],
    );
  }
}
