import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/pressable.dart';
import '../board/board_docs.dart';
import '../board/board_models.dart';
import '../board/board_repository.dart';
import '../board/board_state.dart';
import '../contacts/kit.dart';
import 'docs_models.dart';
import 'docs_repository.dart';
import 'docs_state.dart';

/// Docs in the order the list shows them: pinned, then each folder, then
/// the rest. The first one is what opens when nothing is picked.
List<Doc> docsInListOrder(List<Doc> docs, List<DocFolder> folders) => [
      ...docs.where((d) => d.pinned),
      for (final f in folders) ...docs.where((d) => !d.pinned && d.folderId == f.id),
      ...docs.where((d) => !d.pinned && !folders.any((f) => f.id == d.folderId)),
    ];

/// Asks for one or two short lines of text in a sheet. Null if closed.
Future<List<String>?> askText(
  BuildContext context, {
  required String title,
  required List<({String label, String value, String hint})> fields,
  required String confirm,
}) {
  final controllers = [for (final f in fields) TextEditingController(text: f.value)];
  return showWSheet<List<String>>(
    context,
    width: 380,
    builder: (context) {
      void done() => Navigator.of(context).pop([for (final c in controllers) c.text.trim()]);
      return WSheetBody(
        title: title,
        actions: [
          WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
          WButton(label: confirm, height: 30, primary: true, onTap: done),
        ],
        children: [
          for (var i = 0; i < fields.length; i++)
            WLabeled(
              label: fields[i].label,
              child: WField(controller: controllers[i], hint: fields[i].hint, autofocus: i == 0, onSubmitted: (_) => done()),
            ),
        ],
      );
    },
  );
}

class DocList extends ConsumerStatefulWidget {
  const DocList({super.key, required this.selectedId});
  final String? selectedId;

  @override
  ConsumerState<DocList> createState() => _DocListState();
}

class _DocListState extends ConsumerState<DocList> {
  late final _search = TextEditingController(text: ref.read(docSearchProvider));

  DocsRepository get _repo => ref.read(docsRepositoryProvider);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _newDoc({String? folderId}) async {
    final doc = await _repo.createDoc(folderId: folderId);
    if (!mounted) return;
    _search.clear();
    ref.set(docSearchProvider, '');
    ref.set(selectedDocProvider, doc.id);
  }

  Future<void> _rename(Doc doc) async {
    final out = await askText(
      context,
      title: 'Rename doc',
      confirm: 'Save',
      fields: [
        (label: 'Name', value: doc.title, hint: 'Untitled'),
        (label: 'Note', value: doc.label, hint: 'Like "Draft 3". You can leave this empty.'),
      ],
    );
    if (out != null) await _repo.renameDoc(doc.id, out[0], label: out[1]);
  }

  Future<void> _newFolder({Doc? moveIn}) async {
    final out = await askText(
      context,
      title: 'New folder',
      confirm: 'Make folder',
      fields: [(label: 'Name', value: '', hint: 'Like "Launch"')],
    );
    if (out == null || out[0].isEmpty) return;
    final folder = await _repo.createFolder(out[0]);
    if (moveIn != null) await _repo.moveDoc(moveIn.id, folder.id);
  }

  Future<void> _renameFolder(DocFolder folder) async {
    final out = await askText(
      context,
      title: 'Rename folder',
      confirm: 'Save',
      fields: [(label: 'Name', value: folder.name, hint: 'Folder name')],
    );
    if (out != null && out[0].isNotEmpty) await _repo.renameFolder(folder.id, out[0]);
  }

  Future<void> _delete(Doc doc) async {
    final ok = await confirmWSheet(
      context,
      title: 'Delete "${doc.shownTitle}"?',
      note: 'The doc and its comments go away for everyone. This cannot be undone.',
      confirmLabel: 'Delete',
      danger: true,
    );
    if (!ok) return;
    if (ref.read(selectedDocProvider) == doc.id) ref.set(selectedDocProvider, null);
    await _repo.deleteDoc(doc.id);
  }

  void _docMenu(Rect anchor, Doc doc, List<DocFolder> folders) {
    showWMenu(
      context,
      anchor: anchor,
      width: 230,
      items: [
        WMenuItem(label: 'Rename…', icon: WIcons.pencil, onTap: () => _rename(doc)),
        WMenuItem(
          label: doc.pinned ? 'Unpin' : 'Pin to the top',
          icon: doc.pinned ? WIcons.pinOff : WIcons.pin,
          onTap: () => _repo.setPinned(doc.id, !doc.pinned),
        ),
        const WMenuItem.divider(),
        for (final f in folders)
          WMenuItem(
            label: 'Move to ${f.name}',
            icon: WIcons.folder,
            checked: doc.folderId == f.id,
            onTap: () => _repo.moveDoc(doc.id, f.id),
          ),
        if (doc.folderId != null) WMenuItem(label: 'Take out of the folder', icon: WIcons.folderOpen, onTap: () => _repo.moveDoc(doc.id, null)),
        WMenuItem(label: 'Move to a new folder…', icon: WIcons.folderPlus, onTap: () => _newFolder(moveIn: doc)),
        const WMenuItem.divider(),
        WMenuItem(label: 'Delete…', icon: WIcons.trash, danger: true, onTap: () => _delete(doc)),
      ],
    );
  }

  void _folderMenu(Rect anchor, DocFolder folder) {
    showWMenu(
      context,
      anchor: anchor,
      width: 210,
      items: [
        WMenuItem(label: 'New doc here', icon: WIcons.squarePen, onTap: () => _newDoc(folderId: folder.id)),
        WMenuItem(label: 'Rename…', icon: WIcons.pencil, onTap: () => _renameFolder(folder)),
        const WMenuItem.divider(),
        WMenuItem(
          label: 'Delete folder',
          icon: WIcons.trash,
          danger: true,
          hint: 'Docs in it are kept',
          onTap: () => _repo.deleteFolder(folder.id),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final docs = ref.watch(docsProvider).value ?? const <Doc>[];
    final folders = ref.watch(docFoldersProvider).value ?? const <DocFolder>[];
    final query = ref.watch(docSearchProvider);
    final now = ref.watch(clockProvider)();
    final boards = ref.watch(boardsProvider).value ?? const <Board>[];
    final openBoard = ref.watch(selectedBoardProvider);

    Widget row(Doc d) => _DocRow(
          key: ValueKey(d.id),
          doc: d,
          now: now,
          selected: d.id == widget.selectedId,
          onTap: () {
            ref.set(selectedDocProvider, d.id);
            ref.set(selectedBoardProvider, null);
          },
          onMenu: (anchor) => _docMenu(anchor, d, folders),
        );
    Widget boardRow(Board b) => BoardRow(
          key: ValueKey('board ${b.id}'),
          board: b,
          now: now,
          selected: b.id == openBoard,
          onTap: () => openBoardInDocs(ref, b.id),
          onMenu: (anchor) => boardMenu(context, ref, b, anchor),
        );

    final children = <Widget>[];
    if (query.trim().isNotEmpty) {
      final found = DocsRepository.search(docs, query), maps = BoardRepository.search(boards, query);
      final count = found.length + maps.length;
      children.add(_Header(count == 0 ? 'Nothing found' : 'Found', count: count == 0 ? null : count, first: true));
      children.addAll(found.map(row));
      children.addAll(maps.map(boardRow));
    } else {
      final pinned = docs.where((d) => d.pinned).toList();
      if (pinned.isNotEmpty) {
        children.add(const _Header('Pinned', first: true));
        children.addAll(pinned.map(row));
      }
      children.add(BoardsHeader(first: children.isEmpty));
      children.addAll(boards.map(boardRow));
      if (boards.isEmpty) {
        children.add(Padding(padding: const EdgeInsets.fromLTRB(20, 2, 20, 6), child: Text('Draw ideas together. Make one with +.', style: t.small)));
      }
      for (final f in folders) {
        final inside = docs.where((d) => !d.pinned && d.folderId == f.id).toList();
        children.add(_Header(f.name, icon: WIcons.folder, first: children.isEmpty, onMenu: (anchor) => _folderMenu(anchor, f)));
        children.addAll(inside.map(row));
        if (inside.isEmpty) {
          children.add(Padding(padding: const EdgeInsets.fromLTRB(20, 2, 20, 6), child: Text('No docs in this folder', style: t.small)));
        }
      }
      final rest = docs.where((d) => !d.pinned && !folders.any((f) => f.id == d.folderId)).toList();
      if (rest.isNotEmpty) {
        children.add(_Header('Recent', first: children.isEmpty));
        children.addAll(rest.map(row));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  Expanded(child: Text('Docs', style: t.title)),
                  WIconButton(icon: WIcons.squarePen, label: 'New doc', onTap: _newDoc),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: WField(
            controller: _search,
            height: 28,
            radius: 9,
            padding: const EdgeInsets.only(left: 8, right: 4),
            hint: 'Search docs',
            leading: Icon(WIcons.search, size: 14, color: t.t2),
            onChanged: (v) => ref.set(docSearchProvider, v),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 8),
            children: [
              ...children,
              if (docs.isEmpty && query.trim().isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                  child: Text('No docs yet. Make one with the button above.', style: t.small),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Row(
            children: [
              Icon(WIcons.lock, size: 12, color: t.t2),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  docs.length == 1 ? '1 doc, encrypted' : '${docs.length} docs, all encrypted',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.label, {this.count, this.icon, this.first = false, this.onMenu});
  final String label;
  final int? count;
  final IconData? icon;
  final bool first;
  final void Function(Rect anchor)? onMenu;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, first ? 8 : 14, 12, 5),
      child: SizedBox(
        height: 16,
        child: Row(
          children: [
            if (icon != null) ...[Icon(icon, size: 12, color: t.t2), const SizedBox(width: 5)],
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong)),
            if (count != null) Padding(padding: const EdgeInsets.only(right: 8), child: Text('$count', style: t.caption)),
            if (onMenu != null)
              Builder(
                builder: (anchor) => Pressable(
                  onTap: () => onMenu!(globalRectOf(anchor)),
                  radius: 5,
                  label: 'Folder menu for $label',
                  builder: (context, s) => Container(
                    width: 20,
                    height: 16,
                    decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(5)),
                    child: Icon(WIcons.ellipsis, size: 13, color: t.t2),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DocRow extends ConsumerWidget {
  const _DocRow({super.key, required this.doc, required this.now, required this.selected, required this.onTap, required this.onMenu});
  final Doc doc;
  final DateTime now;
  final bool selected;
  final VoidCallback onTap;
  final void Function(Rect anchor) onMenu;

  String _line(List<DocPresence> here) {
    if (here.isNotEmpty) {
      final names = here.map((p) => p.person.firstName).toList();
      return switch (names.length) {
        1 => '${names[0]} is in this doc',
        2 => '${names[0]} and ${names[1]} are in this doc',
        _ => '${names[0]}, ${names[1]} and ${names.length - 2} more are in this doc',
      };
    }
    if (doc.icon == 'ai') return 'Written by AI from the meeting';
    return doc.preview.isEmpty ? 'No text yet' : doc.preview;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final here = ref.watch(docPresenceProvider(doc.id)).value ?? const <DocPresence>[];
    final second = selected ? const Color(0xD6FFFFFF) : t.t2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 1),
      child: GestureDetector(
        onSecondaryTapUp: (d) => onMenu(d.globalPosition & Size.zero),
        child: Pressable(
          onTap: onTap,
          radius: 11,
          selected: selected,
          label: doc.shownTitle,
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
                          doc.shownTitle,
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
                            label: 'Menu for ${doc.shownTitle}',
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
                          child: Text(docTimeLabel(doc.updatedAt, now), style: t.caption.copyWith(color: second)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 1),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Row(
                    children: [
                      if (doc.icon == 'ai' && here.isEmpty) ...[
                        Icon(WIcons.sparkle, size: 12, color: selected ? Colors.white : t.accentText),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(_line(here), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small.copyWith(color: second)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
