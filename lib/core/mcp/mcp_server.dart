/// A minimal MCP (Model Context Protocol) Streamable HTTP server, enough for
/// a local agent to connect to the app and drive tool calls — see §5.2 of
/// `docs/lyric_proofread_judgment_plan.md`.
///
/// Hand-rolled on `dart:io` (no new packages: `pub.dev` is unreachable in this
/// project's build environment). Scope decisions:
/// - binds `127.0.0.1` only — the app never listens on external interfaces;
/// - mints one bearer token per start; requests without it are refused;
/// - speaks JSON over POST (the JSON response mode of Streamable HTTP) and
///   answers GET with 405 (no server-initiated event stream);
/// - keeps a single session id after `initialize` (returned as the
///   `Mcp-Session-Id` header, required on later calls).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// One tool exposed to the connecting agent.
class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
  });

  final String name;
  final String description;

  /// JSON Schema for the tool arguments.
  final Map<String, dynamic> inputSchema;

  /// Runs the tool; the returned map is serialized into the tool's text
  /// content. Throwing marks the call `isError` without breaking the session.
  final McpToolHandler handler;
}

typedef McpToolHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> arguments);

/// One argument accepted by an [McpPrompt].
class McpPromptArgument {
  const McpPromptArgument({
    required this.name,
    required this.description,
    this.required = false,
  });

  final String name;
  final String description;
  final bool required;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'description': description,
    'required': required,
  };
}

/// One reusable prompt template exposed through `prompts/list` and `prompts/get`.
class McpPrompt {
  const McpPrompt({
    required this.name,
    required this.description,
    this.arguments = const <McpPromptArgument>[],
    required this.handler,
  });

  final String name;
  final String description;
  final List<McpPromptArgument> arguments;
  final McpPromptHandler handler;
}

typedef McpPromptHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> arguments);

/// A running server: where to connect and with what token.
class McpServerHandle {
  McpServerHandle(
    this._server, {
    required this.endpoint,
    required this.token,
    required this.port,
    int Function()? activeSessionCountProvider,
    DateTime? Function()? lastRequestAtProvider,
  }) : _activeSessionCountProvider = activeSessionCountProvider,
       _lastRequestAtProvider = lastRequestAtProvider;

  final Uri endpoint;
  final String token;
  final int port;
  final HttpServer _server;
  final int Function()? _activeSessionCountProvider;
  final DateTime? Function()? _lastRequestAtProvider;

  /// Number of currently active MCP client sessions.
  int get activeSessionCount => _activeSessionCountProvider?.call() ?? 0;

  /// Timestamp of the last authenticated MCP request, if any.
  DateTime? get lastRequestAt => _lastRequestAtProvider?.call();

  Future<void> close() => _server.close(force: true);
}

/// The Streamable HTTP transport and JSON-RPC dispatch.
class McpServer {
  McpServer._({
    required List<McpTool> tools,
    required List<McpPrompt> prompts,
    required String serverName,
    required String serverVersion,
    required String token,
  }) : _tools = {for (final tool in tools) tool.name: tool},
       _prompts = {for (final prompt in prompts) prompt.name: prompt},
       _serverName = serverName,
       _serverVersion = serverVersion,
       _token = token;

  static const String protocolVersion = '2025-03-26';
  static const int _maxSessions = 16;

  final Map<String, McpTool> _tools;
  final Map<String, McpPrompt> _prompts;
  final String _serverName;
  final String _serverVersion;
  final String _token;
  final List<String> _sessions = <String>[];
  DateTime? _lastRequestAt;

  /// Starts the server on the loopback interface. `port` 0 picks a free one.
  /// When [fallbackToEphemeral] is true and binding [port] fails, retries with
  /// port 0.
  static Future<McpServerHandle> start({
    required List<McpTool> tools,
    List<McpPrompt> prompts = const <McpPrompt>[],
    String serverName = 'LyricForgeKTV',
    String serverVersion = '1.0.0',
    int port = 0,
    bool fallbackToEphemeral = false,
  }) async {
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      if (!fallbackToEphemeral || port == 0) rethrow;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    final token = _mintToken();
    final dispatcher = McpServer._(
      tools: tools,
      prompts: prompts,
      serverName: serverName,
      serverVersion: serverVersion,
      token: token,
    );
    server.listen(dispatcher._onRequest);
    return McpServerHandle(
      server,
      endpoint: Uri.parse('http://127.0.0.1:${server.port}/mcp'),
      token: token,
      port: server.port,
      activeSessionCountProvider: () => dispatcher._sessions.length,
      lastRequestAtProvider: () => dispatcher._lastRequestAt,
    );
  }

  static String _mintToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _onRequest(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path != '/mcp') {
      await _sendJson(response, HttpStatus.notFound, <String, dynamic>{
        'error': 'unknown path',
      });
      return;
    }
    final token = _tokenOf(request);
    if (token == null || !_constantTimeEquals(token, _token)) {
      await _sendJson(response, HttpStatus.unauthorized, <String, dynamic>{
        'error': 'missing or bad bearer token',
      });
      return;
    }
    _lastRequestAt = DateTime.now().toUtc();
    switch (request.method) {
      case 'POST':
        await _onPost(request);
      case 'GET':
        response.headers.set('Allow', 'POST, DELETE');
        await _sendJson(
          response,
          HttpStatus.methodNotAllowed,
          <String, dynamic>{'error': 'this server speaks JSON over POST only'},
        );
      case 'DELETE':
        final session = request.headers.value('mcp-session-id');
        if (session != null) {
          _sessions.remove(session);
        } else {
          _sessions.clear();
        }
        response.statusCode = HttpStatus.noContent;
        await response.close();
      default:
        await _sendJson(
          response,
          HttpStatus.methodNotAllowed,
          <String, dynamic>{'error': 'unsupported method'},
        );
    }
  }

  Future<void> _onPost(HttpRequest request) async {
    final response = request.response;
    final body = await utf8.decoder.bind(request).join();
    Object? message;
    try {
      message = jsonDecode(body);
    } on FormatException {
      await _sendJson(response, HttpStatus.badRequest, <String, dynamic>{
        'error': 'body is not JSON',
      });
      return;
    }
    if (message is! Map<String, dynamic>) {
      await _sendJson(response, HttpStatus.badRequest, <String, dynamic>{
        'error': 'one JSON-RPC message per request',
      });
      return;
    }
    final method = message['method'];
    final id = message['id'];
    final isNotification = id == null;
    if (method == 'initialize') {
      final session = _mintToken();
      _sessions.add(session);
      while (_sessions.length > _maxSessions) {
        _sessions.removeAt(0);
      }
      response.headers.set('Mcp-Session-Id', session);
      await _sendResult(response, id, <String, dynamic>{
        'protocolVersion': protocolVersion,
        'capabilities': <String, dynamic>{
          'tools': <String, dynamic>{},
          if (_prompts.isNotEmpty) 'prompts': <String, dynamic>{},
        },
        'serverInfo': <String, dynamic>{
          'name': _serverName,
          'version': _serverVersion,
        },
      });
      return;
    }
    final session = request.headers.value('mcp-session-id');
    if (session == null || !_sessions.contains(session)) {
      await _sendJson(response, HttpStatus.notFound, <String, dynamic>{
        'error': 'unknown session',
      });
      return;
    }
    if (isNotification &&
        method is String &&
        method.startsWith('notifications/')) {
      response.statusCode = HttpStatus.accepted;
      await response.close();
      return;
    }
    if (isNotification) {
      response.statusCode = HttpStatus.accepted;
      await response.close();
      return;
    }
    switch (method) {
      case 'ping':
        await _sendResult(response, id, <String, dynamic>{});
      case 'tools/list':
        await _sendResult(response, id, <String, dynamic>{
          'tools': [
            for (final tool in _tools.values)
              <String, dynamic>{
                'name': tool.name,
                'description': tool.description,
                'inputSchema': tool.inputSchema,
              },
          ],
        });
      case 'tools/call':
        await _onToolsCall(response, id, message);
      case 'prompts/list':
        await _sendResult(response, id, <String, dynamic>{
          'prompts': [
            for (final prompt in _prompts.values)
              <String, dynamic>{
                'name': prompt.name,
                'description': prompt.description,
                if (prompt.arguments.isNotEmpty)
                  'arguments': [
                    for (final arg in prompt.arguments) arg.toJson(),
                  ],
              },
          ],
        });
      case 'prompts/get':
        await _onPromptsGet(response, id, message);
      case 'resources/list':
        await _sendResult(response, id, <String, dynamic>{
          'resources': const [],
        });
      default:
        await _sendError(response, id, -32601, 'unknown method: $method');
    }
  }

  Future<void> _onToolsCall(
    HttpResponse response,
    Object? id,
    Map<String, dynamic> message,
  ) async {
    final params = message['params'];
    if (params is! Map<String, dynamic>) {
      await _sendError(response, id, -32602, 'params must be an object');
      return;
    }
    final name = params['name'];
    final tool = name is String ? _tools[name] : null;
    if (tool == null) {
      await _sendError(response, id, -32602, 'unknown tool: $name');
      return;
    }
    final arguments = params['arguments'];
    final map = arguments is Map<String, dynamic>
        ? arguments
        : <String, dynamic>{};
    try {
      final result = await tool.handler(map);
      await _sendResult(response, id, <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': jsonEncode(result)},
        ],
        'isError': false,
      });
    } on Object catch (error) {
      final raw = '$error';
      final cleaned = raw.startsWith('Bad state: ')
          ? raw.substring('Bad state: '.length)
          : raw;
      await _sendResult(response, id, <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'text',
            'text': jsonEncode(<String, dynamic>{'error': cleaned}),
          },
        ],
        'isError': true,
      });
    }
  }

  Future<void> _onPromptsGet(
    HttpResponse response,
    Object? id,
    Map<String, dynamic> message,
  ) async {
    final params = message['params'];
    if (params is! Map<String, dynamic>) {
      await _sendError(response, id, -32602, 'params must be an object');
      return;
    }
    final name = params['name'];
    final prompt = name is String ? _prompts[name] : null;
    if (prompt == null) {
      await _sendError(response, id, -32602, 'unknown prompt: $name');
      return;
    }
    final arguments = params['arguments'];
    final map = arguments is Map<String, dynamic>
        ? arguments
        : <String, dynamic>{};
    try {
      final result = await prompt.handler(map);
      await _sendResult(response, id, result);
    } on Object catch (error) {
      final raw = '$error';
      final cleaned = raw.startsWith('Bad state: ')
          ? raw.substring('Bad state: '.length)
          : raw;
      await _sendError(response, id, -32603, cleaned);
    }
  }

  Future<void> _sendResult(
    HttpResponse response,
    Object? id,
    Map<String, dynamic> result,
  ) async {
    await _sendJson(response, HttpStatus.ok, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    });
  }

  Future<void> _sendError(
    HttpResponse response,
    Object? id,
    int code,
    String message,
  ) async {
    await _sendJson(response, HttpStatus.ok, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{'code': code, 'message': message},
    });
  }

  Future<void> _sendJson(
    HttpResponse response,
    int status,
    Map<String, dynamic> body,
  ) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }
}

String? _tokenOf(HttpRequest request) {
  final header = request.headers.value('authorization');
  if (header == null || !header.startsWith('Bearer ')) return null;
  return header.substring('Bearer '.length).trim();
}

bool _constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  var diff = aBytes.length ^ bBytes.length;
  final maxLen = aBytes.length > bBytes.length ? aBytes.length : bBytes.length;
  for (var i = 0; i < maxLen; i++) {
    final x = i < aBytes.length ? aBytes[i] : 0;
    final y = i < bBytes.length ? bBytes[i] : 0;
    diff |= x ^ y;
  }
  return diff == 0;
}
