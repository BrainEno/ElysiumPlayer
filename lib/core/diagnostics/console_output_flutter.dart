import 'package:flutter/foundation.dart';

/// Writes redacted log records to the debug console in debug builds only.
void writeConsoleLog(String message) {
  if (!kDebugMode) return;
  debugPrint(message);
}
