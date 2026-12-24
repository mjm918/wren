import 'package:appflowy_editor/appflowy_editor.dart' show Node;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../widgets/toast.dart';
import '../docs/docs_state.dart';
import 'search_index.dart';

/// What the toast says when a found thing is not there any more.
const messageGone = 'This message is gone.';
const chatGone = 'This chat is gone.';
const docGone = 'This doc is gone.';
const docPartGone = 'This part is no longer in the doc.';

bool _hasBlock(Node node, String id) => node.id == id || node.children.any((c) => _hasBlock(c, id));

/// Opens what was found, at the very place: a message in its chat, a part
/// of a doc in the doc. The chat or the doc scrolls there and marks it for a
/// moment.
///
/// A doc that was found by its name alone has no part to show (its
/// [Found.anchor] is empty): it opens at its top.
///
/// False when it is gone. A toast says so, and the app stays where it is.
Future<bool> openFound(BuildContext context, Found found) async {
  // The screen that asked may close while this waits. The app's state stays.
  final app = ProviderScope.containerOf(context, listen: false);
  bool gone(String text) {
    app.read(toastProvider.notifier).show(text, bad: true);
    return false;
  }

  switch (found.kind) {
    case FoundKind.message:
      final chats = app.read(chatsProvider).value;
      if (chats != null && !chats.any((c) => c.id == found.sourceId)) return gone(chatGone);
      var there = false;
      try {
        there = await app.read(chatRepositoryProvider).loadUntil(found.sourceId, found.anchor);
      } on Object {
        // Not reached: the same to the person as "not there".
      }
      if (!there) return gone(messageGone);
      app.read(chatJumpProvider.notifier).set(ChatJump(found.sourceId, found.anchor));
      app.read(selectedChatProvider.notifier).set(found.sourceId);
      app.read(sectionProvider.notifier).set(Section.messenger);
      // The jump may have loaded a lot of old messages: they go when the person leaves this chat.
      app.read(longChatsProvider.notifier).add(found.sourceId);
      return true;

    case FoundKind.doc:
      final repo = app.read(docsRepositoryProvider);
      var known = false, there = false;
      try {
        known = await repo.doc(found.sourceId) != null;
        // No part named: the doc itself is what was found, and it is there.
        if (known) there = found.anchor.isEmpty || _hasBlock((await repo.loadBody(found.sourceId)).root, found.anchor);
      } on Object {
        // Could not be read: the same to the person as "not there".
      }
      if (!known) return gone(docGone);
      if (!there) return gone(docPartGone);
      app.read(docJumpProvider.notifier).set(DocJump(found.sourceId, found.anchor));
      // Picking a doc also closes a mind map that is open in Docs.
      app.read(selectedDocProvider.notifier).set(found.sourceId);
      app.read(sectionProvider.notifier).set(Section.docs);
      return true;
  }
}
