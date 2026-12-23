/// One message from another person's board.
typedef BoardMessage = ({String from, String name, Map<String, dynamic> data});

/// A quick line between people who look at the same board, like the call they
/// are in. Drags, typing and cursors go over it at once. The board is also
/// right without it: every finished change is saved in the board's records.
abstract class BoardLink {
  Stream<BoardMessage> get messages;

  /// [fast]: may get lost on the way; a newer one follows soon.
  Future<void> send(Map<String, dynamic> data, {bool fast});
}
