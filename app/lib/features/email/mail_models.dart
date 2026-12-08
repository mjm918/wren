import 'package:flutter/foundation.dart';

/// What a mail folder is used for.
enum MailFolderRole { inbox, sent, drafts, archive, junk, trash, other }

@immutable
class MailAccount {
  const MailAccount({required this.id, required this.email, this.name = ''});
  final String id;
  final String email;

  /// The person's name, shown on mail they send.
  final String name;

  String get domain => email.contains('@') ? email.split('@').last.toLowerCase() : '';
}

/// What is needed to sign in to a mailbox.
@immutable
class MailSettings {
  const MailSettings({
    required this.email,
    this.password = '',
    this.name = '',
    this.username,
    this.incomingHost = '',
    this.incomingPort = 993,
    this.incomingSecure = true,
    this.outgoingHost = '',
    this.outgoingPort = 465,
    this.outgoingSecure = true,
  });

  final String email;
  final String password;
  final String name;

  /// Sign-in name, when it is not the email address.
  final String? username;
  final String incomingHost;
  final int incomingPort;
  final bool incomingSecure;
  final String outgoingHost;
  final int outgoingPort;
  final bool outgoingSecure;

  MailSettings copyWith({
    String? email,
    String? password,
    String? name,
    String? username,
    String? incomingHost,
    int? incomingPort,
    bool? incomingSecure,
    String? outgoingHost,
    int? outgoingPort,
    bool? outgoingSecure,
  }) =>
      MailSettings(
        email: email ?? this.email,
        password: password ?? this.password,
        name: name ?? this.name,
        username: username ?? this.username,
        incomingHost: incomingHost ?? this.incomingHost,
        incomingPort: incomingPort ?? this.incomingPort,
        incomingSecure: incomingSecure ?? this.incomingSecure,
        outgoingHost: outgoingHost ?? this.outgoingHost,
        outgoingPort: outgoingPort ?? this.outgoingPort,
        outgoingSecure: outgoingSecure ?? this.outgoingSecure,
      );
}

@immutable
class MailFolder {
  const MailFolder({
    required this.id,
    required this.accountId,
    required this.name,
    this.role = MailFolderRole.other,
    this.unread = 0,
    this.total = 0,
  });
  final String id;
  final String accountId;
  final String name;
  final MailFolderRole role;
  final int unread;
  final int total;
}

@immutable
class MailAddress {
  const MailAddress(this.email, [this.name = '']);
  final String email;
  final String name;

  /// The name if there is one, else the address.
  String get label => name.trim().isEmpty ? email : name.trim();

  /// The first name, for "Sent to Lena".
  String get first {
    final n = name.trim();
    if (n.isEmpty) return email;
    final parts = n.split(RegExp(r'\s+'));
    // A company ("Pine Street Print") keeps its whole name.
    return parts.length > 2 ? n : parts.first;
  }

  String get domain => email.contains('@') ? email.split('@').last.toLowerCase() : '';

  @override
  bool operator ==(Object other) => other is MailAddress && other.email.toLowerCase() == email.toLowerCase();
  @override
  int get hashCode => email.toLowerCase().hashCode;
}

/// One row in the mail list: one mail, or a few on the same subject.
@immutable
class MailThread {
  const MailThread({
    required this.id,
    required this.accountId,
    required this.folderId,
    required this.subject,
    required this.from,
    required this.date,
    this.preview = '',
    this.messageIds = const [],
    this.unread = false,
    this.flagged = false,
    this.hasAttachments = false,
    this.fromTeam = false,
    this.important = true,
    this.encrypted = false,
    this.tag,
  });

  final String id;
  final String accountId;
  final String folderId;
  final String subject;

  /// Who the row shows: the last sender, or the first reader in Sent and Drafts.
  final MailAddress from;

  /// When the newest mail in the thread came in.
  final DateTime date;
  final String preview;

  /// The mails of this thread that are in this folder, oldest first.
  final List<String> messageIds;
  final bool unread;
  final bool flagged;
  final bool hasAttachments;

  /// The sender is on the same team (same mail domain as the account).
  final bool fromTeam;

  /// False for bulk mail like newsletters. The mail engine decides.
  final bool important;

  /// True only when the mail engine knows the mail was encrypted end to end.
  /// Normal email is not, so this is false unless the engine says otherwise.
  final bool encrypted;

  /// A short note on the row, like "Needs reply" or "Replied".
  final String? tag;

  int get count => messageIds.length;
}

@immutable
class MailAttachment {
  const MailAttachment({required this.id, required this.name, this.size = 0, this.mime = ''});
  final String id;
  final String name;

  /// Size in bytes.
  final int size;
  final String mime;

  String get _ext => name.contains('.') ? name.split('.').last.toLowerCase() : '';

  /// A plain word for the kind of file.
  String get kind => switch (_ext) {
        'xlsx' || 'xls' || 'csv' || 'numbers' => 'Sheet',
        'pdf' => 'PDF',
        'zip' || 'gz' || 'tar' || '7z' => 'Zip',
        'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' => 'Picture',
        'doc' || 'docx' || 'pages' || 'txt' || 'md' => 'Doc',
        'ppt' || 'pptx' || 'key' => 'Slides',
        'mp3' || 'wav' || 'm4a' => 'Sound',
        'mp4' || 'mov' => 'Video',
        _ => 'File',
      };

  String get sizeLabel {
    if (size >= 1000 * 1000) {
      final mb = size / (1000 * 1000);
      return '${mb >= 10 ? mb.round() : mb.toStringAsFixed(1)} MB';
    }
    if (size >= 1000) return '${(size / 1000).round()} KB';
    return '$size bytes';
  }

  /// Like "Sheet, 48 KB".
  String get meta => size > 0 ? '$kind, $sizeLabel' : kind;
}

@immutable
class MailMessage {
  const MailMessage({
    required this.id,
    required this.threadId,
    required this.from,
    required this.date,
    this.to = const [],
    this.cc = const [],
    this.subject = '',
    this.text = '',
    this.attachments = const [],
    this.unread = false,
    this.flagged = false,
    this.encrypted = false,
    this.mine = false,
  });

  final String id;
  final String threadId;
  final MailAddress from;
  final List<MailAddress> to;
  final List<MailAddress> cc;
  final DateTime date;
  final String subject;

  /// The body as plain text.
  final String text;
  final List<MailAttachment> attachments;
  final bool unread;
  final bool flagged;
  final bool encrypted;

  /// Sent from this account.
  final bool mine;
}

/// A mail on its way out.
@immutable
class OutgoingMail {
  const OutgoingMail({
    this.to = const [],
    this.cc = const [],
    this.bcc = const [],
    this.subject = '',
    this.text = '',
    this.attachments = const [],
    this.inReplyTo,
    this.draftId,
  });

  final List<String> to;
  final List<String> cc;
  final List<String> bcc;
  final String subject;
  final String text;

  /// Paths of files on this computer.
  final List<String> attachments;

  /// Id of the mail this one answers, if any.
  final String? inReplyTo;

  /// Id of the saved draft this mail replaces, if any.
  final String? draftId;
}

/// Something went wrong that the person should read.
class MailProblem implements Exception {
  const MailProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Everything the Email screen needs from a mail engine.
abstract class MailRepository {
  Stream<List<MailAccount>> watchAccounts();

  /// Fills the server names for well-known providers. Null when not known.
  Future<MailSettings?> guessSettings(String email);

  /// Checks the sign-in, then adds the account. Throws [MailProblem].
  Future<MailAccount> addAccount(MailSettings settings);
  Future<void> removeAccount(String accountId);

  Stream<List<MailFolder>> watchFolders(String accountId);
  Stream<List<MailThread>> watchThreads(String accountId, String folderId, {String query = ''});

  /// The mails of one thread, oldest first, with bodies and attachment lists.
  Future<List<MailMessage>> loadThread(String accountId, String folderId, String threadId);

  /// Looks for new mail now.
  Future<void> refresh(String accountId);
  Future<void> setRead(String accountId, String folderId, List<String> messageIds, bool read);
  Future<void> setFlagged(String accountId, String folderId, List<String> messageIds, bool flagged);
  Future<void> archive(String accountId, String folderId, List<String> messageIds);
  Future<void> trash(String accountId, String folderId, List<String> messageIds);

  /// Sends the mail. Throws [MailProblem].
  Future<void> send(String accountId, OutgoingMail mail);
  Future<void> saveDraft(String accountId, OutgoingMail mail);

  /// Saves an attachment to [toPath] and returns where it is.
  Future<String> saveAttachment(String accountId, String folderId, String messageId, String attachmentId, String toPath);
}

/// AI help for mail. Both give text piece by piece, as the model writes it.
abstract class MailAi {
  /// A short summary. One point per line.
  Stream<String> summarize(List<MailMessage> thread);

  /// A first draft of an answer. [instruction] is the tone, like "Friendly".
  Stream<String> draftReply(List<MailMessage> thread, String instruction);
}

/// Splits what someone typed into a "To" box into addresses.
List<String> splitAddresses(String text) =>
    text.split(RegExp(r'[,;\s]+')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

bool looksLikeEmail(String s) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s.trim());
