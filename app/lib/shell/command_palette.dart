import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../features/ai/ai_chat.dart';
import '../features/ai/ai_service.dart';
import '../features/search/ask_everything.dart';
import '../features/search/found_row.dart';
import '../features/search/open_found.dart';
import '../features/search/search_index.dart';
import '../features/search/search_words.dart';
import '../state/app_state.dart';
import '../state/clock.dart';
import '../theme/tokens.dart';
import '../widgets/avatar.dart';
import '../widgets/controls.dart';
import '../widgets/icons.dart';
import '../widgets/pressable.dart';
import '../widgets/select.dart';
import '../widgets/surfaces.dart';

/// Search and ask AI in one place, like Spotlight. Opens with Cmd K.
///
/// It finds chats and parts of Wren by name. With a search index it also
/// finds messages and docs by their words (and by meaning, when smart
/// search is on), and the AI can answer a question from what was found.
class CommandPalette extends ConsumerStatefulWidget {
  const CommandPalette({super.key});

  @override
  ConsumerState<CommandPalette> createState() => _CommandPaletteState();
}

/// One row of the list that the arrow keys can pick.
sealed class _Entry {
  const _Entry();
  String get key;
}

class _AskEntry extends _Entry {
  const _AskEntry();
  @override
  String get key => 'ask';
}

class _ChatEntry extends _Entry {
  const _ChatEntry(this.chat);
  final Chat chat;
  @override
  String get key => 'chat ${chat.id}';
}

class _GoEntry extends _Entry {
  const _GoEntry(this.section);
  final Section section;
  @override
  String get key => 'go ${section.name}';
}

class _FoundEntry extends _Entry {
  const _FoundEntry(this.found);
  final Found found;
  @override
  String get key => 'found ${found.id}';
}

/// The times a search can be narrowed down to.
enum _When {
  any('Any time'),
  today('Today'),
  week('Last 7 days'),
  month('Last 30 days'),
  year('This year');

  const _When(this.label);
  final String label;

  /// The earliest time that still counts. Null: any.
  DateTime? from(DateTime now) => switch (this) {
        any => null,
        today => DateTime(now.year, now.month, now.day),
        week => DateTime(now.year, now.month, now.day - 6),
        month => DateTime(now.year, now.month, now.day - 29),
        year => DateTime(now.year),
      };
}

/// A line in one of the "narrow it down" boxes: what it says and what it
/// stands for. Null stands for "all".
typedef _Choice<T> = (String label, T? value);

class _CommandPaletteState extends ConsumerState<CommandPalette> {
  /// How long typing has to rest before the index is asked.
  static const _pause = Duration(milliseconds: 160);

  /// The name of this window's talk with the AI.
  static const _place = 'search';

  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  late final AskEverythingController _asker;
  String _q = '';

  // What the index found. It stays on the screen while a newer search runs,
  // so the list does not flicker while the person types.
  Timer? _wait;
  int _round = 0;
  SearchResults? _found;
  bool _failed = false;

  /// The row picked with the arrow keys. Null: the usual first one.
  String? _pickedKey;

  /// The id of the found thing that is being opened.
  String? _opening;

  /// True while the AI's answer is shown in place of the list.
  bool _answer = false;

  // Narrowing down.
  List<PersonRef> _people = const [];
  String? _personId, _chatId;
  _When _when = _When.any;
  FoundKind? _kind;

  bool get _narrowed => _personId != null || _chatId != null || _when != _When.any || _kind != null;

  @override
  void initState() {
    super.initState();
    _asker = ref.read(askEverythingProvider(_place).notifier);
    if (ref.read(searchIndexProvider) != null) _loadPeople();
  }

  Future<void> _loadPeople() async {
    try {
      final people = await ref.read(chatRepositoryProvider).findPeople('');
      if (mounted) setState(() => _people = people);
    } on Object {
      // Without the list, a search can still be narrowed down to "You".
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _asker.clearLater();
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _close() => ref.set(paletteOpenProvider, false);

  // ---- finding ------------------------------------------------------------

  SearchQuery _query(String text) => SearchQuery(
        text,
        kinds: {?_kind},
        sourceIds: [?_chatId],
        personIds: [?_personId],
        from: _when.from(ref.read(clockProvider)()),
      );

  bool get _searchOn => ref.read(searchIndexProvider) != null && (ref.read(indexStatusProvider).value?.on ?? true);

  void _typed(String v) {
    setState(() {
      _q = v;
      _pickedKey = null;
      // A new question: the old answer makes room for the list again.
      if (_answer) {
        _answer = false;
        _asker.clear();
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _search();
  }

  /// Asks the index, a moment after the last key. An answer that comes back
  /// after a newer search was started is dropped.
  void _search({bool now = false}) {
    _wait?.cancel();
    final round = ++_round;
    final index = ref.read(searchIndexProvider);
    final text = _q.trim();
    if (index == null || text.isEmpty || !_searchOn) {
      if (_found != null || _failed) {
        setState(() {
          _found = null;
          _failed = false;
        });
      }
      return;
    }
    final query = _query(text);
    _wait = Timer(now ? Duration.zero : _pause, () async {
      SearchResults? got;
      try {
        got = await index.search(query);
      } on Object {
        got = null;
      }
      if (!mounted || round != _round) return;
      setState(() {
        _found = got ?? const SearchResults();
        _failed = got == null;
      });
    });
  }

  void _narrow(VoidCallback change) {
    setState(() {
      change();
      _pickedKey = null;
      // The answer was for the old choice: back to the list.
      if (_answer) {
        _answer = false;
        _asker.clear();
      }
    });
    _search(now: true);
    _focus.requestFocus();
  }

  // ---- opening ------------------------------------------------------------

  void _openChat(Chat c) {
    ref.set(sectionProvider, Section.messenger);
    ref.set(selectedChatProvider, c.id);
    _close();
  }

  Future<void> _openFound(Found found) async {
    if (_opening != null) return;
    setState(() => _opening = found.id);
    final opened = await openFound(context, found);
    if (!mounted) return;
    setState(() => _opening = null);
    // When it is gone, a toast says so and this window stays as it is.
    if (opened) _close();
  }

  bool get _canAsk => ref.read(aiServiceProvider) != null && _searchOn;

  void _askAi() {
    final q = _q.trim();
    if (q.isEmpty || !_canAsk || _answer) return;
    _asker.clear();
    setState(() => _answer = true);
    // The answer is read from the same boxes as the list: From, In, When and Kind.
    _asker.ask(q, within: _query(q));
  }

  void _backToList() {
    _asker.clear();
    setState(() => _answer = false);
    _focus.requestFocus();
  }

  /// [byKey] is true for the Enter key, false for a click.
  void _activate(_Entry entry, {bool byKey = false}) {
    switch (entry) {
      case _AskEntry():
        if (_canAsk) {
          _askAi();
        } else if (!byKey) {
          _close();
        }
      case _ChatEntry(:final chat):
        _openChat(chat);
      case _GoEntry(:final section):
        ref.set(sectionProvider, section);
        _close();
      case _FoundEntry(:final found):
        _openFound(found);
    }
  }

  // ---- the keyboard -------------------------------------------------------

  List<_Entry> _entries = const [];

  /// The row Enter opens: the one picked with the arrows, else the first
  /// row under "Ask AI", else "Ask AI". With nothing typed, none.
  String? get _picked {
    if (_entries.any((e) => e.key == _pickedKey)) return _pickedKey;
    if (_q.trim().isEmpty || _entries.isEmpty) return null;
    return _entries.firstWhere((e) => e is! _AskEntry, orElse: () => _entries.first).key;
  }

  void _move(int step) {
    if (_entries.isEmpty) return;
    final at = _entries.indexWhere((e) => e.key == _picked);
    final next = at < 0 ? (step > 0 ? 0 : _entries.length - 1) : (at + step).clamp(0, _entries.length - 1);
    setState(() => _pickedKey = _entries[next].key);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (!_answer) return KeyEventResult.ignored; // The shell closes the window.
      _backToList();
      return KeyEventResult.handled;
    }
    if (_answer) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      _move(key == LogicalKeyboardKey.arrowDown ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      // Enter that ends the typing of a Chinese or Japanese word is not for us.
      if (_text.value.composing.isValid || !_focus.hasFocus) return KeyEventResult.ignored;
      final keys = HardwareKeyboard.instance;
      if (Platform.isMacOS ? keys.isMetaPressed : keys.isControlPressed) {
        _askAi();
      } else {
        _enter();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _enter() {
    final entry = _entries.where((e) => e.key == _picked).firstOrNull;
    if (entry != null) _activate(entry, byKey: true);
  }

  // ---- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final index = ref.watch(searchIndexProvider);
    final status = ref.watch(indexStatusProvider).value;
    final ai = ref.watch(aiServiceProvider);
    final searchOn = index != null && (status?.on ?? true);
    final canAsk = ai != null && searchOn;
    final q = _q.trim().toLowerCase();

    // With search on, the names make room for what was found.
    final named = chats.where((c) => q.isEmpty || c.name.toLowerCase().contains(q)).take(searchOn && q.isNotEmpty ? 3 : 5).toList();
    final sections = Section.values.where((s) => q.isNotEmpty && s.label.toLowerCase().contains(q)).toList();
    final found = searchOn && q.isNotEmpty ? (_found?.hits ?? const <Found>[]) : const <Found>[];
    _entries = [
      if (q.isNotEmpty) const _AskEntry(),
      for (final c in named) _ChatEntry(c),
      for (final s in sections) _GoEntry(s),
      for (final f in found) _FoundEntry(f),
    ];
    final picked = _picked;
    final talk = _answer ? ref.watch(askEverythingProvider(_place)) : null;

    Widget row(_Entry e, Widget Function(bool selected) child) => _PickSpot(key: ValueKey(e.key), picked: e.key == picked, child: child(e.key == picked));

    final chatName = _chatId == null ? null : chats.where((c) => c.id == _chatId).firstOrNull?.name;
    final list = <Widget>[
      if (q.isNotEmpty) ...[
        const _Head('Ask AI'),
        row(
          const _AskEntry(),
          (selected) => _Row(
            icon: WIcons.sparkle,
            label: _q.trim(),
            hint: !canAsk
                ? 'Needs AI set up'
                : ai.local
                    ? (chatName == null ? 'Answer from your chats and docs' : 'Answer from $chatName')
                    : 'Sends what it finds to ${ai.modelName}',
            selected: selected,
            onTap: () => _activate(const _AskEntry()),
          ),
        ),
      ],
      if (named.isNotEmpty) ...[
        _Head(q.isEmpty ? 'Recent chats' : 'Chats'),
        for (final c in named)
          row(
            _ChatEntry(c),
            (selected) => _Row(
              icon: c.kind == ChatKind.channel ? WIcons.hash : null,
              leading: c.kind == ChatKind.channel ? null : Avatar(name: c.name, size: 20, ai: c.kind == ChatKind.ai),
              label: c.name,
              hint: switch (c.kind) { ChatKind.channel => 'Channel', ChatKind.person => 'Person', ChatKind.ai => 'AI' },
              selected: selected,
              onTap: () => _openChat(c),
            ),
          ),
      ],
      if (sections.isNotEmpty) ...[
        const _Head('Go to'),
        for (final s in sections)
          row(_GoEntry(s), (selected) => _Row(icon: s.icon, label: s.label, hint: 'Part of Wren', selected: selected, onTap: () => _activate(_GoEntry(s)))),
      ],
      if (found.isNotEmpty) ...[
        _Head(switch (_kind) { FoundKind.message => 'Messages', FoundKind.doc => 'Docs', null => 'Messages and docs' }),
        for (final f in found)
          row(_FoundEntry(f), (selected) => FoundRow(found: f, selected: selected, busy: _opening == f.id, onTap: () => _openFound(f))),
      ] else if (searchOn && q.isNotEmpty && _found != null)
        _NothingFound(failed: _failed, narrowed: _narrowed, results: _found!, smart: status?.smart.step ?? SmartStep.off),
      // Search was turned off in Settings: say so once, where it is missed.
      if (index != null && !searchOn && q.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
          child: Text('Finding messages and docs is turned off. You can turn it on in Settings.', style: t.caption.copyWith(height: 1.4)),
        ),
    ];

    final field = SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.only(left: 18, right: 16),
        child: WField(
          controller: _text,
          focusNode: _focus,
          autofocus: true,
          bare: true,
          height: 56,
          fontSize: 18,
          hint: 'Search or ask AI',
          leading: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Icon(WIcons.search, size: 20, color: t.t2),
          ),
          trailing: const [Kbd('esc')],
          onChanged: _typed,
          // The Enter key is handled in [_onKey]. This is for keyboards that
          // only tell the text field.
          onSubmitted: (_) {
            if (!_answer) _enter();
            _focus.requestFocus();
          },
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        // With search on, the list keeps one height: nothing jumps while the
        // person types and results come and go.
        final listHeight = (box.maxHeight - 132 - 24 - 56 - 1 - 44 - 34).clamp(160.0, 400.0);
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: _close,
                child: ColoredBox(color: t.scrim),
              ).animate().fadeIn(duration: const Duration(milliseconds: 90)),
            ),
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 132, left: 16, right: 16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onKey,
                    child: PopPanel(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          field,
                          const Hairline(),
                          if (!searchOn)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: list),
                            )
                          else ...[
                            _filters(chats),
                            SizedBox(
                              height: listHeight,
                              child: talk != null
                                  ? _answerView(talk)
                                  : SingleChildScrollView(
                                      controller: _scroll,
                                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: list),
                                    ),
                            ),
                            _footer(status, ai, canAsk, talk),
                          ],
                        ],
                      ),
                    ),
                  ),
                )
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 90))
                    .scale(begin: const Offset(.94, .94), end: const Offset(1, 1), duration: WMotion.open, curve: WMotion.spring, alignment: Alignment.topCenter)
                    .moveY(begin: -6, end: 0, duration: WMotion.open, curve: WMotion.easeOut),
              ),
            ),
          ],
        );
      },
    );
  }

  /// The four boxes that narrow a search down: who, where, when, what.
  Widget _filters(List<Chat> chats) {
    final me = ref.read(chatRepositoryProvider).me;
    final people = <_Choice<String>>[
      ('Anyone', null),
      ('You', me.id),
      for (final p in _people)
        if (p.id != me.id) (p.name, p.id),
    ];
    final places = <_Choice<String>>[
      ('Any chat', null),
      for (final c in chats)
        if (c.kind != ChatKind.ai) (c.name, c.id),
    ];
    final times = <_Choice<_When>>[for (final w in _When.values) (w.label, w == _When.any ? null : w)];
    const kinds = <_Choice<FoundKind>>[('Any kind', null), ('Messages', FoundKind.message), ('Docs', FoundKind.doc)];

    Widget box<T>(String hint, List<_Choice<T>> items, T? value, ValueChanged<T?> onPick) => Expanded(
          child: WSelect<_Choice<T>>(
            items: items,
            labelOf: (c) => c.$1,
            hint: hint,
            height: 28,
            radius: 8,
            value: items.where((c) => c.$2 == value).firstOrNull ?? items.first,
            onPick: (c) => _narrow(() => onPick(c.$2)),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Row(
        spacing: 8,
        children: [
          box<String>('From', people, _personId, (id) => _personId = id),
          box<String>('In', places, _chatId, (id) {
            _chatId = id;
            // A chat holds messages only.
            if (id != null && _kind == FoundKind.doc) _kind = null;
          }),
          box<_When>('When', times, _when == _When.any ? null : _when, (w) => _when = w ?? _When.any),
          box<FoundKind>('Kind', kinds, _kind, (k) {
            _kind = k;
            if (k == FoundKind.doc) _chatId = null;
          }),
        ],
      ),
    );
  }

  /// The AI's answer to what was typed, with the sources it used as rows.
  Widget _answerView(AiChatState talk) {
    final t = context.wt;
    final answer = talk.turns.where((turn) => !turn.mine).lastOrNull;
    final chatName = _chatId == null ? null : (ref.read(chatsProvider).value ?? const <Chat>[]).where((c) => c.id == _chatId).firstOrNull?.name;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The question is in the box above. This says where the answer
          // comes from.
          Row(
            children: [
              Icon(WIcons.sparkle, size: 13, color: t.accentText),
              const SizedBox(width: 6),
              Expanded(
                child: Text(chatName == null ? 'Answer from your chats and docs' : 'Answer from $chatName', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (answer != null) EverythingAnswer(turn: answer, opening: _opening, onOpen: _openFound),
          if (talk.error != null) Text(talk.error!, style: t.caption.copyWith(color: t.bad, height: 1.4)),
        ],
      ),
    );
  }

  /// The quiet line at the bottom: what search is doing, and the keys.
  Widget _footer(IndexStatus? status, AiService? ai, bool canAsk, AiChatState? talk) {
    final t = context.wt;
    final String note;
    if (talk != null) {
      // With nothing found the AI was not asked, so nothing went anywhere.
      final asked = talk.turns.any((turn) => !turn.mine && !turn.note);
      note = !asked
          ? ''
          : ai == null || ai.local
              ? 'Answered on this $deviceWord. Nothing left it.'
              : 'What was found went to ${ai.modelName} with your own key.';
    } else if (status?.problem != null) {
      note = status!.problem!;
    } else if (status != null && status.readingHistory) {
      // The one quiet line about a search that may miss things.
      final where = '${countText(status.chatsDone)} of ${manyText(status.chats, 'chat')}';
      note = status.paused ? 'Paused. Old messages read: $where.' : 'Still reading old messages: $where.';
    } else {
      note = '';
    }
    Widget key(String keys, String does) => Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(mainAxisSize: MainAxisSize.min, children: [Kbd(keys), const SizedBox(width: 5), Text(does, style: t.caption)]),
        );
    return Container(
      height: 34,
      padding: const EdgeInsets.only(left: 18, right: 12),
      color: t.f1,
      child: Row(
        children: [
          Expanded(child: Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
          if (_answer)
            WButton(label: 'Back to results', height: 24, trailing: const Kbd('esc'), onTap: _backToList)
          else ...[
            key('↑↓', 'Move'),
            key(Platform.isMacOS ? 'Return' : 'Enter', 'Open'),
            if (canAsk) key(Platform.isMacOS ? '⌘ Return' : 'Ctrl Enter', 'Ask AI'),
          ],
        ],
      ),
    );
  }
}

/// Scrolls its row into view when the arrow keys pick it.
class _PickSpot extends StatefulWidget {
  const _PickSpot({super.key, required this.picked, required this.child});
  final bool picked;
  final Widget child;

  @override
  State<_PickSpot> createState() => _PickSpotState();
}

class _PickSpotState extends State<_PickSpot> {
  @override
  void didUpdateWidget(_PickSpot old) {
    super.didUpdateWidget(old);
    if (widget.picked && !old.picked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = context.findRenderObject();
        final view = Scrollable.maybeOf(context);
        if (box is! RenderBox || view == null) return;
        // Only moves the list when the row is not fully on the screen.
        final port = view.context.findRenderObject()! as RenderBox;
        final top = box.localToGlobal(Offset.zero, ancestor: port).dy;
        if (top < 0) {
          Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
        } else if (top + box.size.height > port.size.height) {
          Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// What the list says when no message and no doc was found.
class _NothingFound extends StatelessWidget {
  const _NothingFound({required this.failed, required this.narrowed, required this.results, required this.smart});
  final bool failed, narrowed;
  final SearchResults results;
  final SmartStep smart;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    // One quiet line, and only here, where finding by meaning could have
    // helped: search looked at the words alone and found nothing.
    final String? why = failed || results.usedMeaning
        ? null
        : switch (smart) {
            SmartStep.off => 'Search looked for these words only. Smart search, in Settings, also finds things by what they mean.',
            SmartStep.ready => null,
            _ => 'Smart search is not ready yet, so search looked for these words only.',
          };
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            failed
                ? 'Search did not work. Try again.'
                : narrowed
                    ? 'No message or doc fits. The boxes above narrow it down.'
                    : 'No message or doc has these words.',
            style: t.body.copyWith(color: failed ? t.bad : t.t2),
          ),
          if (why != null) ...[const SizedBox(height: 3), Text(why, style: t.caption.copyWith(height: 1.4))],
        ],
      ),
    );
  }
}

class _Head extends StatelessWidget {
  const _Head(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Text(text, style: context.wt.captionStrong),
      );
}

class _Row extends StatelessWidget {
  const _Row({this.icon, this.leading, required this.label, this.hint, this.selected = false, this.onTap});
  final IconData? icon;
  final Widget? leading;
  final String label;
  final String? hint;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 9,
      builder: (context, s) {
        final fg = selected ? Colors.white : t.tx;
        final fg2 = selected ? const Color(0xE0FFFFFF) : t.t2;
        return AnimatedContainer(
          duration: WMotion.fast,
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: selected ? t.accent : (s.hovered ? t.f2 : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              if (leading != null) leading! else Icon(icon, size: 16, color: fg2),
              const SizedBox(width: 10),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: fg, height: 1.2))),
              if (hint != null) ...[const SizedBox(width: 10), Text(hint!, style: t.small.copyWith(color: fg2, height: 1.2))],
            ],
          ),
        );
      },
    );
  }
}
