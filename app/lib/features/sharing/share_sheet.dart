import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../backend/spaces.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import '../contacts/kit.dart' show showWSheet;
import '../contacts/people.dart';

/// The sharing of lists, calendars and docs. Null when there is no team
/// server (sample data): the Share buttons then say so.
final shareSheetSharingProvider = Provider<SpaceSharing?>((ref) => null);

/// Opens the window to choose who can see a list, calendar or doc.
Future<void> showShareSheet(BuildContext context, {required String kind, required String id, required String title}) =>
    showWSheet<void>(context, width: 420, builder: (_) => ShareSheet(kind: kind, id: id, title: title));

class ShareSheet extends ConsumerStatefulWidget {
  const ShareSheet({super.key, required this.kind, required this.id, required this.title});
  final String kind;
  final String id;
  final String title;

  @override
  ConsumerState<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends ConsumerState<ShareSheet> {
  final _search = TextEditingController();
  StreamSubscription<Audience>? _sub;
  Audience? _who;
  String? _problem;
  bool _busy = false;

  SpaceSharing? get _sharing => ref.read(shareSheetSharingProvider);

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    _listen();
  }

  void _listen() {
    final sharing = _sharing;
    if (sharing == null) return;
    unawaited(_sub?.cancel());
    _sub = sharing.watch(widget.kind, widget.id).listen(
      (a) {
        if (mounted) setState(() => _who = a);
      },
      onError: (Object e) {
        if (mounted) setState(() => _problem = _say(e));
      },
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _search.dispose();
    super.dispose();
  }

  String _say(Object e) => e is SharingProblem ? e.message : 'That did not work. Check your connection and try again.';

  Future<void> _do(Future<void> Function(SpaceSharing s) action) async {
    final sharing = _sharing;
    if (sharing == null || _busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await action(sharing);
      _who = await sharing.audience(widget.kind, widget.id);
    } on Object catch (e) {
      _problem = _say(e);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final sharing = ref.watch(shareSheetSharingProvider);
    final people = ref.watch(teamPeopleProvider).value ?? const <Person>[];
    final byId = {for (final p in people) p.id: p};
    final who = _who;
    final me = sharing?.hub.me;

    Widget body;
    if (sharing == null) {
      body = Text('Sharing needs your team\'s server. You are looking at sample data.', style: t.body.copyWith(color: t.t2));
    } else if (who == null) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text(_problem ?? 'Looking up who can see this…', style: t.body.copyWith(color: _problem == null ? t.t2 : t.bad))),
      );
    } else if (who.mineOnly) {
      body = Text('This is private to you. It cannot be shared.', style: t.body.copyWith(color: t.t2));
    } else {
      final inside = {...who.people, ...who.invited};
      final q = _search.text.trim().toLowerCase();
      final matches = q.isEmpty
          ? const <Person>[]
          : [for (final p in people) if (!inside.contains(p.id) && p.id != me && p.name.toLowerCase().contains(q)) p];
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Segmented(
            items: const ['Only people added', 'Everyone in the team'],
            index: who.everyone ? 1 : 0,
            onChanged: _busy ? (_) {} : (i) => _do((s) => s.setEveryone(widget.kind, widget.id, i == 1)),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: Icon(LucideIcons.lock, size: 13, color: t.t2)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  who.everyone
                      ? 'Everyone in the team can read and change it. It stays encrypted: the server cannot read it.'
                      : 'Only the people below can read it. It is encrypted for them alone, not for the server or the rest of the team.',
                  style: t.caption.copyWith(height: 1.35),
                ),
              ),
            ],
          ),
          if (!who.everyone) ...[
            const SizedBox(height: 14),
            WField(
              controller: _search,
              hint: 'Add people by name',
              height: 30,
              radius: 9,
              autofocus: true,
              padding: const EdgeInsets.only(left: 8, right: 4),
              leading: Icon(LucideIcons.userPlus, size: 14, color: t.t2),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: WMotion.easeOut,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (q.isNotEmpty && matches.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text('No teammate matches "${_search.text.trim()}".', style: t.caption),
                    ),
                  for (final p in matches.take(5))
                    _PersonRow(
                      key: ValueKey('add-${p.id}'),
                      person: p,
                      note: 'Add',
                      onTap: _busy
                          ? null
                          : () {
                              _search.clear();
                              _do((s) => s.add(widget.kind, widget.id, [p.id]));
                            },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Text('People who can see it', style: t.caption.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final id in [...who.people, ...who.invited])
                    _PersonRow(
                      key: ValueKey(id),
                      person: byId[id] ?? Person(id: id, name: id == me ? 'You' : _shortName(id)),
                      note: id == me ? 'You' : (who.invited.contains(id) ? 'Added, not opened yet' : 'Can read and change'),
                      trailing: id == me
                          ? null
                          : WIconButton(
                              icon: LucideIcons.x,
                              label: 'Stop sharing with ${byId[id]?.name ?? _shortName(id)}',
                              size: 26,
                              iconSize: 14,
                              onTap: _busy ? null : () => _do((s) => s.removePerson(widget.kind, widget.id, id)),
                            ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text('When you stop sharing with someone, Wren deletes it from their computer and the server stops giving it to them. Copies they made themselves, like a screenshot, can\'t be taken back.', style: t.caption.copyWith(height: 1.35)),
          ],
        ],
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Share “${widget.title.trim().isEmpty ? 'Untitled' : widget.title.trim()}”', style: t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 14),
          body,
          if (_problem != null && who != null) ...[
            const SizedBox(height: 10),
            Text(_problem!, style: t.caption.copyWith(color: t.bad)),
          ],
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (_busy) ...[
                SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.6, color: t.t2)),
                const SizedBox(width: 10),
              ],
              WButton(label: 'Done', height: 30, primary: true, onTap: () => Navigator.of(context).pop()),
            ],
          ),
        ],
      ),
    );
  }
}

String _shortName(String userId) => userId.startsWith('@') ? userId.substring(1).split(':').first : userId;

class _PersonRow extends StatelessWidget {
  const _PersonRow({super.key, required this.person, required this.note, this.trailing, this.onTap});
  final Person person;
  final String note;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 8,
      label: person.name,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: BoxDecoration(color: s.hovered && onTap != null ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            Avatar(name: person.name, color: person.color, size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                  Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
