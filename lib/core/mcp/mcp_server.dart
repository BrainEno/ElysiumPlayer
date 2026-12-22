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

/// A running server: where to connect and with what token.
class McpServerHandle {
  McpServerHandle(
    this._server, {
    required this.endpoint,
    required this.token,
    required this.port,
  });

  final Uri endpoint;
  final String token;
  final int port;
  final HttpServer _server;

  Future<void> close() => _server.close(force: true);
}

/// The Streamable HTTP transport and JSON-RPC dispatch.
class McpServer {
  McpServer._({
    required List<McpTool> tools,
    required String serverName,
    required String serverVersion,
    required String token,
  }) : _tools = {for (final tool in tools) tool.name: tool},
       _serverName = serverName,
       _serverVersion = serverVersion,
       _token = token;

  static const String protocolVersion = '2025-03-26';
  static const int _maxSessions = 16;

  final Map<String, McpTool> _tools;
  final String _serverName;
  final String _serverVersion;
  final String _token;
  final List<String> _sessions = <String>[];

  /// Starts the server on the loopback interface. `port` 0 picks a free one.
  /// When [fallbackToEphemeral] is true and binding [port] fails, retries with
  /// port 0.
  static Future<McpServerHandle> start({
    required List<McpTool> tools,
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
    if (token == null || token != _token) {
      await _sendJson(response, HttpStatus.unauthorized, <String, dynamic>{
        'error': 'missing or bad bearer token',
      });
      return;
    }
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
        'capabilities': <String, dynamic>{'tools': <String, dynamic>{}},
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
        await _sendResult(response, id, <String, dynamic>{'prompts': const []});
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
