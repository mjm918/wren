import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/record_store.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../docs/docs_state.dart' show selectedDocProvider;
import 'board_models.dart';
import 'board_repository.dart';
import 'board_seed.dart';

/// Where mind maps are kept. Default: an in-memory store with one sample
/// board. The real app overrides this with the encrypted store.
final boardStoreProvider = Provider<RecordStore>((ref) {
  final clock = ref.watch(clockProvider);
  final store = MemoryRecordStore(me: 'aina', clock: () => clock().millisecondsSinceEpoch);
  seedBoardDemo(store, clock());
  ref.onDispose(store.dispose);
  return store;
});

final boardRepositoryProvider = Provider<BoardRepository>((ref) => BoardRepository(ref.watch(boardStoreProvider), clock: ref.watch(clockProvider)));

/// Every mind map I can see, newest change first.
final boardsProvider = StreamProvider<List<Board>>((ref) => ref.watch(boardRepositoryProvider).watchBoards());

/// One mind map by id, for its title. Null while loading and when it is gone.
final boardProvider = Provider.family<Board?, String>((ref, id) {
  for (final b in ref.watch(boardsProvider).value ?? const <Board>[]) {
    if (b.id == id) return b;
  }
  return null;
});

/// The mind map open in Docs. Null: a doc is open. Picking a doc anywhere in
/// the app closes the mind map.
final selectedBoardProvider = NotifierProvider<Val<String?>, String?>(_OpenBoard.new);

class _OpenBoard extends Val<String?> {
  _OpenBoard() : super(null);

  @override
  String? build() {
    ref.listen(selectedDocProvider, (_, doc) {
      if (doc != null) state = null;
    });
    return null;
  }
}

/// Opens a mind map in Docs.
void openBoardInDocs(WidgetRef ref, String id) {
  ref.set(selectedDocProvider, null);
  ref.set(selectedBoardProvider, id);
}
