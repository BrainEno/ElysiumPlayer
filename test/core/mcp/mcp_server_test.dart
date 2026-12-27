import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyric_forge_ktv/core/mcp/mcp_server.dart';

Future<Map<String, dynamic>> _post(
  McpServerHandle handle,
  String sessionId,
  Map<String, dynamic> body,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(handle.endpoint);
    request.headers.set('Authorization', 'Bearer ${handle.token}');
    if (sessionId.isNotEmpty) {
      request.headers.set('Mcp-Session-Id', sessionId);
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return <String, dynamic>{
      'status': response.statusCode,
      'sessionId': response.headers.value('mcp-session-id') ?? sessionId,
      'body': text.isEmpty ? <String, dynamic>{} : jsonDecode(text),
    };
  } finally {
    client.close(force: true);
  }
}

void main() {
  late McpServerHandle handle;

  setUp(() async {
    handle = await McpServer.start(
      tools: [
        McpTool(
          name: 'echo',
          description: 'Echo the argument back.',
          inputSchema: const <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'word': <String, dynamic>{'type': 'string'},
            },
          },
          handler: (arguments) async => <String, dynamic>{
            'echoed': arguments['word'],
          },
        ),
        McpTool(
          name: 'boom',
          description: 'Always throws.',
          inputSchema: const <String, dynamic>{'type': 'object'},
          handler: (arguments) async => throw StateError('exploded'),
        ),
      ],
    );
  });

  tearDown(() async {
    await handle.close();
  });

  test('没有令牌就拒绝', () async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(handle.endpoint);
      request.write(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'ping',
        }),
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, HttpStatus.unauthorized);
    } finally {
      client.close(force: true);
    }
  });

  test('initialize 发会话号，工具面可列出', () async {
    final init = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': <String, dynamic>{'protocolVersion': '2025-03-26'},
    });
    expect(init['status'], HttpStatus.ok);
    final session = init['sessionId'] as String;
    expect(session, isNotEmpty);
    final result = init['body']['result'] as Map<String, dynamic>;
    expect(result['protocolVersion'], McpServer.protocolVersion);
    expect((result['serverInfo'] as Map)['name'], 'LyricForgeKTV');

    await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    });

    final list = await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final tools = (list['body']['result'] as Map)['tools'] as List;
    expect(tools, hasLength(2));
    expect((tools.first as Map)['name'], 'echo');
  });

  test('tools/call 返回文本内容，抛错标 isError', () async {
    final init = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    final session = init['sessionId'] as String;
    final echo = await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': <String, dynamic>{
        'name': 'echo',
        'arguments': <String, dynamic>{'word': '你好'},
      },
    });
    final echoResult = echo['body']['result'] as Map<String, dynamic>;
    expect(echoResult['isError'], false);
    final content = (echoResult['content'] as List).first as Map;
    expect(jsonDecode(content['text'] as String), <String, dynamic>{
      'echoed': '你好',
    });

    final boom = await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': <String, dynamic>{'name': 'boom'},
    });
    final boomResult = boom['body']['result'] as Map<String, dynamic>;
    expect(boomResult['isError'], true);

    final missing = await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': <String, dynamic>{'name': 'ghost'},
    });
    expect(missing['body']['error']['code'], -32602);
  });

  test('GET 拒流，DELETE 结束会话', () async {
    final init = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    final session = init['sessionId'] as String;

    final client = HttpClient();
    try {
      final get = await client.getUrl(handle.endpoint);
      get.headers.set('Authorization', 'Bearer ${handle.token}');
      final getResponse = await get.close();
      await getResponse.drain<void>();
      expect(getResponse.statusCode, HttpStatus.methodNotAllowed);

      final delete = await client.deleteUrl(handle.endpoint);
      delete.headers.set('Authorization', 'Bearer ${handle.token}');
      delete.headers.set('Mcp-Session-Id', session);
      final deleteResponse = await delete.close();
      await deleteResponse.drain<void>();
      expect(deleteResponse.statusCode, HttpStatus.noContent);
    } finally {
      client.close(force: true);
    }

    final after = await _post(handle, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'ping',
    });
    expect(after['status'], HttpStatus.notFound);
  });

  test('会话号不对就 404', () async {
    final init = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    expect(init['sessionId'], isNotEmpty);
    final bad = await _post(handle, 'not-the-session', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'ping',
    });
    expect(bad['status'], HttpStatus.notFound);
  });

  test('支持多会话重连与 prompts/resources 空列表', () async {
    final init1 = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    final init2 = await _post(handle, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'initialize',
    });
    final s1 = init1['sessionId'] as String;
    final s2 = init2['sessionId'] as String;
    expect(s1, isNot(s2));

    final prompts = await _post(handle, s1, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'prompts/list',
    });
    expect((prompts['body']['result'] as Map)['prompts'], isEmpty);

    final resources = await _post(handle, s2, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'resources/list',
    });
    expect((resources['body']['result'] as Map)['resources'], isEmpty);
  });

  test('首选端口被占用时可自动回退到随机端口', () async {
    final second = await McpServer.start(
      tools: const [],
      port: handle.port,
      fallbackToEphemeral: true,
    );
    addTearDown(second.close);
    expect(second.port, greaterThan(0));
    expect(second.port, isNot(handle.port));
  });

  test('支持 prompts/list、prompts/get 与活跃会话统计', () async {
    final withPrompts = await McpServer.start(
      tools: const [],
      prompts: [
        McpPrompt(
          name: 'proofread_demo',
          description: 'Demo proofreading prompt',
          arguments: const [
            McpPromptArgument(
              name: 'projectId',
              description: 'Target project ID',
            ),
          ],
          handler: (args) async => <String, dynamic>{
            'description': 'Demo workflow',
            'messages': [
              {
                'role': 'user',
                'content': {
                  'type': 'text',
                  'text': 'Proofread ${args['projectId'] ?? 'default'}',
                },
              },
            ],
          },
        ),
      ],
    );
    addTearDown(withPrompts.close);

    expect(withPrompts.activeSessionCount, 0);
    expect(withPrompts.lastRequestAt, isNull);

    final init = await _post(withPrompts, '', <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    final session = init['sessionId'] as String;
    expect(withPrompts.activeSessionCount, 1);
    expect(withPrompts.lastRequestAt, isNotNull);
    expect(
      (init['body']['result']['capabilities'] as Map).containsKey('prompts'),
      isTrue,
    );

    final listed = await _post(withPrompts, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'prompts/list',
    });
    final promptsList = listed['body']['result']['prompts'] as List;
    expect(promptsList, hasLength(1));
    expect(promptsList.first['name'], 'proofread_demo');

    final fetched = await _post(withPrompts, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'prompts/get',
      'params': {
        'name': 'proofread_demo',
        'arguments': {'projectId': 'p42'},
      },
    });
    final messages = fetched['body']['result']['messages'] as List;
    expect(messages.first['content']['text'], 'Proofread p42');

    final missing = await _post(withPrompts, session, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'prompts/get',
      'params': {'name': 'does_not_exist'},
    });
    expect(missing['body']['error']['code'], -32602);
  });
}
