import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The current time. Screens read the time through this, never straight from
/// the system, so tests and screenshots can freeze the date.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
