import 'package:uuid/uuid.dart';

/// Correlation identity for one observed operation and its child spans.
///
/// IDs are opaque and contain no project, song, path, or user information.
class TraceContext {
  TraceContext({
    required this.traceId,
    required this.spanId,
    this.parentSpanId,
  });

  factory TraceContext.root() {
    final uuid = const Uuid();
    return TraceContext(
      traceId: uuid.v4().replaceAll('-', ''),
      spanId: uuid.v4().replaceAll('-', '').substring(0, 16),
    );
  }

  final String traceId;
  final String spanId;
  final String? parentSpanId;

  TraceContext child() => TraceContext(
    traceId: traceId,
    spanId: const Uuid().v4().replaceAll('-', '').substring(0, 16),
    parentSpanId: spanId,
  );

  Map<String, Object?> toJson() => {
    'traceId': traceId,
    'spanId': spanId,
    if (parentSpanId != null) 'parentSpanId': parentSpanId,
  };
}
