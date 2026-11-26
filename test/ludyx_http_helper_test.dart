import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_ludyx/src/common/extensions/lua_extension.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http;

class FakeTransport implements LudyxHttpTransport {
  final List<Uri> calls = [];
  Completer<LudyxHttpResult>? gate;
  LudyxHttpResult? result;
  Object? error;

  @override
  Future<LudyxHttpResult> get(Uri uri) {
    calls.add(uri);
    final pending = gate;
    if (pending != null) {
      return pending.future;
    }
    final failure = error;
    if (failure != null) {
      return Future<LudyxHttpResult>.error(failure);
    }
    return Future<LudyxHttpResult>.value(result);
  }
}

class HttpHarness {
  HttpHarness({
    required this.transport,
    Set<String> allowedHosts = const {'example.com'},
  }) {
    helper = LudyxHelper(
      ludyx,
    ).withHttpHelper(allowedHosts: allowedHosts, transport: transport);
    helper.setup();
  }

  final FlutterLudyx ludyx = FlutterLudyx();
  final FakeTransport transport;
  late final LudyxHelper helper;

  void invoke(String urlLiteral, {String? callback}) {
    final function = callback ?? recorder;
    ludyx.state.loadString('''
      function run()
        Http.get($urlLiteral, $function)
        after_get = true
      end
    ''');
    ludyx.state.call(0, 0);
    ludyx.state.getGlobal('run');
    ludyx.state.call(0, 0);
  }

  Future<void> settle() => pumpEventQueue();

  Object? global(String name) {
    ludyx.state.getGlobal(name);
    final value = ludyx.state.toDart(-1);
    ludyx.state.pop(1);
    return value;
  }
}

const recorder = '''
function(res)
  called = true
  saw_after = after_get
  status = res.status
  body = res.body
  if res.error == nil then
    error_nil = true
  else
    error_nil = false
    err = res.error
  end
  if res.json == nil then
    json_nil = true
  else
    json_nil = false
    if res.json.title == nil then
      title_nil = true
    else
      title = res.json.title
    end
    completed = res.json.completed
    first = res.json[1]
    second = res.json[2]
  end
end
''';

void main() {
  test('200 json object is delivered after Http.get returns', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(
        status: 200,
        body: '{"title":"hello","completed":false}',
      );
    final harness = HttpHarness(
      transport: transport,
      allowedHosts: {'Example.COM'},
    );

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(transport.calls, [Uri.parse('https://example.com/todo')]);
    expect(harness.global('called'), true);
    expect(harness.global('saw_after'), true);
    expect(harness.global('status'), 200);
    expect(harness.global('title'), 'hello');
    expect(harness.global('completed'), false);
    expect(harness.global('error_nil'), true);
  });

  test('json null field is lua nil', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 200, body: '{"title":null}');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('json_nil'), false);
    expect(harness.global('title_nil'), true);
  });

  test('json array uses 1-based indexes', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 200, body: '["a","b"]');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('first'), 'a');
    expect(harness.global('second'), 'b');
  });

  test('non-json body leaves json nil', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 200, body: 'not-json');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('json_nil'), true);
    expect(harness.global('body'), 'not-json');
  });

  test('json primitive leaves json nil', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 200, body: '42');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('json_nil'), true);
    expect(harness.global('body'), '42');
  });

  test('404 with a json object sets json and leaves error nil', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 404, body: '{"title":"missing"}');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('status'), 404);
    expect(harness.global('json_nil'), false);
    expect(harness.global('title'), 'missing');
    expect(harness.global('error_nil'), true);
  });

  test('transport failure sets status 0 and error', () async {
    final transport = FakeTransport()..error = StateError('offline');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(harness.global('status'), 0);
    expect(harness.global('json_nil'), true);
    expect(harness.global('error_nil'), false);
    expect(harness.global('err'), contains('offline'));
  });

  test('host outside the allowlist does not call the transport', () async {
    final transport = FakeTransport();
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://other.example/todo"');
    await harness.settle();

    expect(transport.calls, isEmpty);
    expect(harness.global('called'), true);
    expect(harness.global('saw_after'), true);
    expect(harness.global('status'), 0);
    expect(harness.global('error_nil'), false);
  });

  test('file scheme does not call the transport', () async {
    final transport = FakeTransport();
    final harness = HttpHarness(transport: transport);

    harness.invoke('"file://example.com/x"');
    await harness.settle();

    expect(transport.calls, isEmpty);
    expect(harness.global('status'), 0);
    expect(harness.global('error_nil'), false);
    expect(harness.global('err'), 'Http.get url scheme is not allowed');
  });

  test('malformed url does not call the transport', () async {
    final transport = FakeTransport();
    final harness = HttpHarness(transport: transport);

    harness.invoke('"http://[::1"');
    await harness.settle();

    expect(transport.calls, isEmpty);
    expect(harness.global('status'), 0);
    expect(harness.global('error_nil'), false);
  });

  test('non-string url does not call the transport', () async {
    final transport = FakeTransport();
    final harness = HttpHarness(transport: transport);

    harness.invoke('1');
    await harness.settle();

    expect(transport.calls, isEmpty);
    expect(harness.global('status'), 0);
    expect(harness.global('error_nil'), false);
    expect(harness.global('err'), 'Http.get url must be a string');
  });

  test(
    'non-function callback prints and does not call the transport',
    () async {
      final transport = FakeTransport();
      final harness = HttpHarness(transport: transport);
      final logs = <String>[];
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      try {
        harness.invoke('"https://example.com/todo"', callback: '1');
        await harness.settle();
      } finally {
        debugPrint = previous;
      }

      expect(transport.calls, isEmpty);
      expect(harness.global('called'), isNull);
      expect(logs, contains('Http.get callback must be a function'));
    },
  );

  test('302 is returned and the transport is called once', () async {
    final transport = FakeTransport()
      ..result = LudyxHttpResult(status: 302, body: '');
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    await harness.settle();

    expect(transport.calls, hasLength(1));
    expect(harness.global('status'), 302);
    expect(harness.global('json_nil'), true);
    expect(harness.global('error_nil'), true);
  });

  test('dispose before completion drops the callback', () async {
    final transport = FakeTransport()..gate = Completer<LudyxHttpResult>();
    final harness = HttpHarness(transport: transport);

    harness.invoke('"https://example.com/todo"');
    harness.helper.dispose();
    transport.gate!.complete(
      LudyxHttpResult(status: 200, body: '{"title":"late"}'),
    );
    await harness.settle();

    expect(harness.global('called'), isNull);
  });

  test('package transport does not follow redirects', () async {
    http.BaseRequest? recorded;
    final client = http.MockClient((request) async {
      recorded = request;
      return http.Response('', 302);
    });
    final transport = PackageHttpTransport(client: client);

    final result = await transport.get(Uri.parse('https://example.com/x'));

    expect(recorded?.followRedirects, isFalse);
    expect(result.status, 302);
  });
}
