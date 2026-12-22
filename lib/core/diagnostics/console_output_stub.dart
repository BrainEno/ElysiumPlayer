/// Pure-Dart fallback used when `dart:ui` (Flutter) is unavailable, such as
/// CLI tools run via `dart run`. Records still go to `MemoryLogSink` and any
/// attached file sinks; nothing is printed to stdout so CLI output stays clean.
void writeConsoleLog(String message) {}
