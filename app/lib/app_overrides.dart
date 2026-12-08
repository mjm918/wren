import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;

import 'backend/real.dart';
import 'links/app_links.dart';

/// Everything the app swaps in at start: the real servers (unless [demo],
/// which runs on sample data) and the links between the parts of the app.
///
/// [dataDir] is where this device keeps its data. Tests pass a temporary folder.
Future<List<Override>> appOverrides({bool demo = false, Directory? dataDir}) async => [
      if (!demo) ...await realBackends(dataDir: dataDir),
      ...appLinks(),
    ];
