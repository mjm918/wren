import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/surfaces.dart';
import 'add_account.dart';
import 'compose_sheet.dart';
import 'mail_actions.dart';
import 'mail_list.dart';
import 'mail_state.dart';
import 'reading_pane.dart';

/// Email: the mail list on the left and the open mail on the right.
///
/// Keys: Cmd+N writes a new mail, Cmd+Enter sends, Delete moves the open
/// mail to the bin, Esc closes what is open on top.
class EmailScreen extends ConsumerStatefulWidget {
  const EmailScreen({super.key});

  static const listWidth = 340.0;

  @override
  ConsumerState<EmailScreen> createState() => _EmailScreenState();
}

class _EmailScreenState extends ConsumerState<EmailScreen> {
  final _scope = FocusScopeNode(debugLabel: 'Email');
  final _compose = GlobalKey<ComposeSheetState>();

  @override
  void initState() {
    super.initState();
    // Take the keyboard, so the keys work as soon as the screen shows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scope.requestFocus();
      _openFirst(ref.read(mailViewProvider));
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  /// With nothing open, the newest mail opens by itself. Not while searching.
  void _openFirst(MailView v) {
    if (v.thread != null || !v.threadsLoaded || v.shown.isEmpty) return;
    if (ref.read(mailQueryProvider).isNotEmpty) return;
    mailOpen(ref, v.shown.first);
  }

  bool get _typing => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final keys = HardwareKeyboard.instance;
    final cmd = Platform.isMacOS ? keys.isMetaPressed : keys.isControlPressed;
    final composing = ref.read(mailComposeProvider) != null;
    final adding = ref.read(mailAddingProvider);
    final menu = ref.read(mailMenuOpenProvider);

    if (key == LogicalKeyboardKey.escape) {
      if (composing) {
        ref.set(mailComposeProvider, null);
      } else if (adding) {
        ref.set(mailAddingProvider, false);
      } else if (menu) {
        ref.set(mailMenuOpenProvider, false);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (composing) {
      if (cmd && key == LogicalKeyboardKey.enter) {
        _compose.currentState?.send();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (adding || ref.read(mailViewProvider).account == null) return KeyEventResult.ignored;
    if (cmd && key == LogicalKeyboardKey.keyN) {
      mailCompose(ref);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) && !cmd && !_typing) {
      if (ref.read(mailViewProvider).thread == null) return KeyEventResult.ignored;
      mailTrash(ref);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final v = ref.watch(mailViewProvider);
    final compose = ref.watch(mailComposeProvider);
    final adding = ref.watch(mailAddingProvider);
    final menu = ref.watch(mailMenuOpenProvider);
    // Opening a mail changes the view again, so it waits until this change is done.
    ref.listen(mailViewProvider, (_, _) {
      Future.microtask(() {
        if (mounted) _openFirst(ref.read(mailViewProvider));
      });
    });

    final Widget body;
    if (!v.loaded) {
      body = const SizedBox.expand();
    } else if (v.account == null) {
      body = const AddAccount(key: ValueKey('first'));
    } else {
      body = Stack(
        children: [
          const Row(
            children: [
              SizedBox(width: EmailScreen.listWidth, child: MailList()),
              Hairline(vertical: true),
              Expanded(child: ReadingPane()),
            ],
          ),
          if (menu) ...[
            Positioned.fill(
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => ref.set(mailMenuOpenProvider, false)),
            ),
            Positioned(
              left: 12,
              top: 44,
              bottom: 12,
              child: Align(
                alignment: Alignment.topLeft,
                child: const MailboxMenu()
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 140))
                    .scale(
                      begin: const Offset(.94, .94),
                      end: const Offset(1, 1),
                      duration: const Duration(milliseconds: 300),
                      curve: WMotion.spring,
                      alignment: Alignment.topLeft,
                    )
                    .moveY(begin: -6, end: 0, duration: const Duration(milliseconds: 300), curve: WMotion.easeOut),
              ),
            ),
          ],
          if (adding) const Positioned.fill(child: AddAccount(key: ValueKey('more'), sheet: true)),
          if (compose != null) Positioned.fill(child: ComposeSheet(key: _compose, start: compose, accountId: v.account!.id)),
        ],
      );
    }

    return FocusScope(node: _scope, onKeyEvent: _key, child: body);
  }
}
