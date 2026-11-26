import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_ludyx/src/common/extensions/lua_extension.dart';
import 'package:flutter_ludyx/src/helper/ludyx_http_helper.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
