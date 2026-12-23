import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';

/// Shows a new recovery key once, with a Copy button. Used when signing in
/// on a first device and in Settings.
class RecoveryKeyCard extends StatelessWidget {
  const RecoveryKeyCard({super.key, required this.recoveryKey, required this.copied, required this.onCopied});

  /// null while the key is being made.
  final String? recoveryKey;
  final bool copied;
  final VoidCallback onCopied;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final key = recoveryKey;
    Widget copy({required bool done}) => WButton(
          label: done ? 'Copied' : 'Copy',
          icon: done ? WIcons.check : null,
          onTap: key == null || done != copied
              ? null
              : () {
                  Clipboard.setData(ClipboardData(text: key));
                  onCopied();
                },
        );
    return WCard(
      padding: const EdgeInsets.fromLTRB(14, 11, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Recovery key', style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.35)),
                    if (key == null)
                      const ShimmerText('Making your key…')
                    else
                      SelectableText(
                        key,
                        style: TextStyle(
                          fontFamily: Platform.isMacOS ? 'Menlo' : 'Consolas',
                          fontFamilyFallback: const ['SF Mono', 'Consolas', 'monospace'],
                          fontSize: 12.5,
                          height: 1.4,
                          letterSpacing: .2,
                          color: t.tx,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              // "Copied" is the wider of the two. It sets the size, so the
              // button and the key next to it stay where they are on a click.
              Stack(
                alignment: Alignment.center,
                children: [
                  Visibility(visible: copied, maintainSize: true, maintainAnimation: true, maintainState: true, child: copy(done: true)),
                  if (!copied) Positioned.fill(child: copy(done: false)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 7),
          Text('Keep it safe. It opens your chats if you lose every device.', style: t.caption),
        ],
      ),
    );
  }
}
