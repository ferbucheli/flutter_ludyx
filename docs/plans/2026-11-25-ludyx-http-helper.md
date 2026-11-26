# Ludyx Http Helper Implementation Plan

> **For agentic workers:** Use `mobiai-mobile-executing-plans-with-subagents` (recommended) or `mobiai-mobile-executing-plans` to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** Let a Lua screen call `Http.get` and branch on the response, without opening the Lua sandbox.

**Architecture:** `LudyxHttpHelper` registers an `Http` global the same way `LudyxNavigatorHelper` registers `Navigator`. `Http.get` returns immediately, checks scheme and an exact host allowlist, and delivers one result table on a later turn through `LudyxFn.protectCall` (`pCall`). Redirects are not followed. JSON objects and arrays are pushed from Dart with 1-based list indexes and Lua nil for JSON null.

**Tech Stack:** Dart, Flutter, `lua_dardo_plus` 0.3.1, `package:http`

**Platform:** Flutter

**Spec:** `docs/designs/2026-11-25-ludyx-http-helper-design.md`

---

## File map

- Create: `lib/src/helper/ludyx_http_helper.dart`
- Create: `test/lua_push_test.dart`
- Create: `test/ludyx_http_helper_test.dart`
- Modify: `lib/src/common/types/lua_fn.dart`
- Modify: `lib/src/helper/base_ludyx_helper.dart`
- Modify: `lib/src/helper/ludyx_helper.dart`
- Modify: `lib/flutter_ludyx.dart`
- Modify: `example/lib/main.dart`
- Modify: `example/assets/lua/view/home.lua`
- Modify: `README.md`

Do not edit `flutter_ludyx_annotations`, `flutter_ludyx_generator`, or `example/test/widget_test.dart`.

Task 1 finishes before Task 2. Task 2 finishes before Tasks 3 and 4. Tasks 3 and 4 touch different files and can run in parallel after Task 2. Task 5 waits for both.

---

### Task 1: Push JSON null and JSON arrays

JSON `null` and JSON arrays travel through `LuaFnExtension.push`. The extension is on `Object`, so a null map value has no `push`. Lists go through `asMap()`, which uses keys `0..n-1`. Lua sequences start at `1`. Nested `forEach` values are `dynamic`, and extension methods are not applied to a `dynamic` receiver, so nested calls must go through a library-private function whose parameter type is `Object?`.

**Files:**
- Modify: `lib/src/common/types/lua_fn.dart`
- Test: `test/lua_push_test.dart`

- [ ] **Step 1: Write the failing test**

Create `test/lua_push_test.dart`:

```dart
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('list indexes start at 1 and null map values become nil', () {
    final ludyx = FlutterLudyx();
    ludyx.state.loadString(r'''
      function probe_list(value)
        return { first = value[1], second = value[2] }
      end

      function probe_map(value)
        return { title_nil = value.title == nil }
      end
    ''');
    ludyx.state.call(0, 0);

    final list = ludyx.callFn<Map>('probe_list', [
      ['a', 'b'],
    ]);
    final map = ludyx.callFn<Map>('probe_map', [
      {'title': null},
    ]);

    expect(list['first'], 'a');
    expect(list['second'], 'b');
    expect(map['title_nil'], true);
  });
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/lua_push_test.dart`

Expected: FAIL. The list assertion sees `'b'` at index 1, or the map call throws `NoSuchMethodError` on null.

- [ ] **Step 3: Write the minimal implementation**

Replace the extension at the bottom of `lib/src/common/types/lua_fn.dart` with:

```dart
void _pushLua(LuaState ls, Object? value) {
  switch (value) {
    case null:
      ls.pushNil();
    case bool():
      ls.pushBoolean(value);
    case int():
      ls.pushInteger(value);
    case double():
      ls.pushNumber(value);
    case String():
      ls.pushString(value);
    case List():
      ls.createTable(value.length, 0);
      for (var i = 0; i < value.length; i++) {
        _pushLua(ls, value[i]);
        ls.setI(-2, i + 1);
      }
    case Map():
      ls.createTable(0, value.length);
      value.forEach((key, nested) {
        _pushLua(ls, key);
        _pushLua(ls, nested);
        ls.setTable(-3);
      });
    default:
      ls.pushNil();
  }
}

extension LuaFnExtension on Object? {
  void push(LuaState ls) => _pushLua(ls, this);
}
```

Add this method to `LudyxFn`, below `call`:

```dart
  /// Calls the function in protected mode.
  ///
  /// Returns the Lua error message, or null when the call succeeds.
  /// Return values from the Lua function are discarded.
  String? protectCall([List<Object?> args = const []]) {
    if (_disposed) {
      throw StateError('Cannot call a disposed LuaFunction');
    }

    state.rawGetI(luaRegistryIndex, refId);

    if (!state.isFunction(-1)) {
      state.pop(1);
      throw StateError('Registry reference $refId is not a function');
    }

    for (final arg in args) {
      arg.push(state);
    }

    final status = state.pCall(args.length, 0, 0);
    if (status == ThreadStatus.luaOk) {
      return null;
    }

    final message = state.toStr(-1) ?? '$status';
    state.pop(1);
    return message;
  }
```

`ThreadStatus` comes from the existing `package:lua_dardo_plus/lua.dart` import.

- [ ] **Step 4: Run the test to verify it passes**

Run: `flutter test test/lua_push_test.dart`

Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lib/src/common/types/lua_fn.dart test/lua_push_test.dart
git commit -m "fix: push Lua sequences and nil for JSON values"
```

---

### Task 2: Http.get success path

**Files:**
- Create: `lib/src/helper/ludyx_http_helper.dart`
- Modify: `lib/src/helper/base_ludyx_helper.dart`
- Modify: `lib/src/helper/ludyx_helper.dart`
- Modify: `lib/flutter_ludyx.dart`
- Test: `test/ludyx_http_helper_test.dart`

- [ ] **Step 1: Write the failing test**

Create `test/ludyx_http_helper_test.dart`:

```dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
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
    helper = LudyxHelper(ludyx).withHttpHelper(
      allowedHosts: allowedHosts,
      transport: transport,
    );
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
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/ludyx_http_helper_test.dart`

Expected: FAIL to compile, because `LudyxHttpTransport` and `withHttpHelper` are not defined.

- [ ] **Step 3: Write the minimal implementation**

Add `void dispose() {}` to `BaseLudyxHelper` in `lib/src/helper/base_ludyx_helper.dart`:

```dart
abstract class BaseLudyxHelper(final FlutterLudyx ludyx) {
  void setup();

  void dispose() {}
}
```

Create `lib/src/helper/ludyx_http_helper.dart`:

```dart
// ignore_for_file: public_member_api_docs

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_ludyx/src/helper/base_ludyx_helper.dart';
import 'package:http/http.dart' as http;
import 'package:lua_dardo_plus/lua.dart';

abstract interface class LudyxHttpTransport {
  Future<LudyxHttpResult> get(Uri uri);
}

class LudyxHttpResult({required final int status, required final String body});

class PackageHttpTransport implements LudyxHttpTransport {
  PackageHttpTransport({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  var _closed = false;

  @override
  Future<LudyxHttpResult> get(Uri uri) async {
    final request = http.Request('GET', uri)..followRedirects = false;
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    return LudyxHttpResult(status: response.statusCode, body: response.body);
  }

  void close() {
    if (_closed || !_ownsClient) {
      return;
    }
    _closed = true;
    _client.close();
  }
}

class LudyxHttpHelper(
  super.ludyx, {
  required final Set<String> allowedHosts,
  final LudyxHttpTransport? transport,
}) extends BaseLudyxHelper {
  late final LudyxHttpTransport _transport = transport ?? PackageHttpTransport();
  late final Set<String> _allowed = {
    for (final host in allowedHosts) host.toLowerCase(),
  };
  final Set<LudyxFn> _pending = {};
  var _disposed = false;

  @override
  void setup() {
    ludyx.state
      ..createTable(0, 1)
      ..pushString('get')
      ..pushDartFunction(_onGet)
      ..setTable(-3)
      ..setGlobal('Http');
  }

  @override
  void dispose() {
    _disposed = true;
    final pending = List<LudyxFn>.of(_pending);
    _pending.clear();
    for (final callback in pending) {
      callback.dispose();
    }
    final owned = _transport;
    if (owned is PackageHttpTransport && transport == null) {
      owned.close();
    }
  }

  int _onGet(LuaState state) {
    if (!state.isFunction(2)) {
      debugPrint('Http.get callback must be a function');
      return 0;
    }

    final callback = state.toDart(2);
    if (callback is! LudyxFn) {
      debugPrint('Http.get callback must be a function');
      return 0;
    }

    final url = state.toDart(1);
    if (url is! String) {
      _reject(callback, 'Http.get url must be a string');
      return 0;
    }

    final uri = Uri.tryParse(url);
    final rejection = _rejection(uri);
    if (rejection != null) {
      _reject(callback, rejection);
      return 0;
    }

    _pending.add(callback);
    _transport.get(uri!).then(
      (result) => _deliver(callback, _resultTable(result)),
      onError: (Object error) => _deliver(callback, {
        'status': 0,
        'body': '',
        'json': null,
        'error': '$error',
      }),
    );
    return 0;
  }

  String? _rejection(Uri? uri) {
    if (uri == null) {
      return 'Http.get url is malformed';
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return 'Http.get url scheme is not allowed';
    }
    if (uri.host.isEmpty || !_allowed.contains(uri.host)) {
      return 'Http.get host is not allowed';
    }
    return null;
  }

  void _reject(LudyxFn callback, String message) {
    _pending.add(callback);
    scheduleMicrotask(() {
      _deliver(callback, {
        'status': 0,
        'body': '',
        'json': null,
        'error': message,
      });
    });
  }

  void _deliver(LudyxFn callback, Map<String, Object?> result) {
    if (!_pending.remove(callback)) {
      return;
    }
    if (_disposed) {
      callback.dispose();
      return;
    }
    final error = callback.protectCall([result]);
    if (error != null) {
      debugPrint(error);
    }
    callback.dispose();
  }

  Map<String, Object?> _resultTable(LudyxHttpResult result) {
    return {
      'status': result.status,
      'body': result.body,
      'json': _jsonOrNull(result.body),
      'error': null,
    };
  }

  Object? _jsonOrNull(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map || decoded is List) {
        return decoded;
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}
```

In `lib/src/helper/ludyx_helper.dart`, import the new helper and add the two methods. Place `withHttpHelper` after `withFlutterHelper`:

```dart
import 'package:flutter_ludyx/src/helper/ludyx_http_helper.dart';
```

```dart
  /// Include http helper on this run
  LudyxHelper withHttpHelper({
    required Set<String> allowedHosts,
    LudyxHttpTransport? transport,
  }) => apply(
    () => _helpers.add(
      LudyxHttpHelper(ludyx, allowedHosts: allowedHosts, transport: transport),
    ),
  );
```

Add `dispose` next to `setup`:

```dart
  /// Release helper resources for this run
  void dispose() {
    for (final helper in _helpers) {
      helper.dispose();
    }
  }
```

Export the transport types from `lib/flutter_ludyx.dart` after the helper exports:

```dart
export 'package:flutter_ludyx/src/helper/ludyx_http_helper.dart'
    show LudyxHttpTransport, LudyxHttpResult, PackageHttpTransport;
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `flutter test test/ludyx_http_helper_test.dart`

Expected: PASS. `saw_after` is true, which locks that the callback did not run before `Http.get` returned. The allowlist `Example.COM` matches `example.com`.

- [ ] **Step 5: Commit**

```bash
git add lib/src/helper/ludyx_http_helper.dart lib/src/helper/base_ludyx_helper.dart lib/src/helper/ludyx_helper.dart lib/flutter_ludyx.dart test/ludyx_http_helper_test.dart
git commit -m "feat: add sandboxed Http.get host global"
```

---

### Task 3: Response shapes, rejections, and dispose

The helper from Task 2 already implements these branches. Each test locks one row of the spec table. If a test fails, change only the branch named in that step.

**Files:**
- Test: `test/ludyx_http_helper_test.dart`

- [ ] **Step 1: Add the response-shape tests**

Append these tests inside `main`, after the 200 object test:

```dart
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
```

- [ ] **Step 2: Run the response-shape tests**

Run: `flutter test test/ludyx_http_helper_test.dart`

Expected: PASS

- [ ] **Step 3: Add the rejection, transport, redirect, and dispose tests**

Append inside `main`:

```dart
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

    harness.invoke('"file:///tmp/x"');
    await harness.settle();

    expect(transport.calls, isEmpty);
    expect(harness.global('status'), 0);
    expect(harness.global('error_nil'), false);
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
  });

  test('non-function callback prints and does not call the transport', () async {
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
  });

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
```

`debugPrint` is already imported by `package:flutter/foundation.dart` in this file.

- [ ] **Step 4: Run the full helper file**

Run: `flutter test test/ludyx_http_helper_test.dart`

Expected: PASS. Every spec row is covered. No test opens a socket.

- [ ] **Step 5: Commit**

```bash
git add test/ludyx_http_helper_test.dart
git commit -m "test: cover Http.get responses, rejections, and dispose"
```

---

### Task 4: Example screen

**Files:**
- Modify: `example/lib/main.dart`
- Modify: `example/assets/lua/view/home.lua`

- [ ] **Step 1: Keep the helper and dispose it**

In `_BaseScreenState`, add the field next to `ludyx`:

```dart
  late final LudyxHelper _helper;
```

Replace `_setupHelpers`:

```dart
  void _setupHelpers() {
    _helper = LudyxHelper(ludyx)
        .withModuleSearcher()
        .withLogger()
        .withNavigatorHelper(navigatorKey)
        .withHttpHelper(allowedHosts: {'jsonplaceholder.typicode.com'})
        .withFlutterHelper(_rebuild);
    _helper.setup();
  }
```

Add `dispose` to `_BaseScreenState`:

```dart
  @override
  void dispose() {
    _helper.dispose();
    component.dispose();
    super.dispose();
  }
```

- [ ] **Step 2: Request the todo once from home.lua**

Replace `example/assets/lua/view/home.lua` with:

```lua
local UI = require("components");

local value = 0
local title = "Loading…"
local detail = ""
local started = false

local function loadTodo()
  if started then
    return
  end
  started = true
  Http.get("https://jsonplaceholder.typicode.com/todos/1", function(res)
    if res.status == 200 and res.json ~= nil then
      title = tostring(res.json.title)
      if res.json.completed then
        detail = "Done"
      else
        detail = "Open"
      end
    else
      title = "Unavailable"
      detail = ""
    end
    Flutter.rebuild()
  end)
end

local function HomeView()
  loadTodo()
  return UI.MultiWidget({
    direction = "vertical",
    crossAlignment = "center",
    alignment = "center",
    spacing = 16,
    children = {
      UI.TextWidget({
        value = "Home Screen",
        style = {
          fontSize = 24,
          fontWeight = 600
        }
      }),
      UI.ClickableWidget({
        onClick = function()
          Navigator.pushNamed("/detail")
        end,
        child = UI.TextWidget({
          value = "Open Detail"
        }),
      }),
      UI.TextWidget({
        value = title,
      }),
      UI.TextWidget({
        value = detail,
      }),
      UI.TextWidget({
        value = "set the counter below",
      }),
      UI.TextWidget({
        value = tostring(value),
        style = {
          fontSize = 28,
          fontWeight = 800
        }
      }),
      UI.ClickableWidget({
        onClick = function()
          value = value + 1
          Flutter.rebuild();
        end,
        child = UI.TextWidget({
          value = "increase"
        }),
      })
    }
  })
end

return HomeView
```

`started` lives in the module. `require` caches that module for the screen's Lua state, so `Flutter.rebuild` does not send a second GET. The counter and the detail route stay.

- [ ] **Step 3: Analyze the example**

Run: `flutter analyze` from `example/`

Expected: no new issues in `example/lib/main.dart`. This command does not boot the app and does not prove the network call.

- [ ] **Step 4: Commit**

```bash
git add example/lib/main.dart example/assets/lua/view/home.lua
git commit -m "feat: load the example home copy from Http.get"
```

---

### Task 5: Document the helper and verify

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Add the helper row and the contract**

In the Built-in Helpers table, add this row after the `withFlutterHelper` row:

```markdown
| `withHttpHelper(allowedHosts:)` | `Http.get(url, callback)` | `GET`s an `http` or `https` URL whose host is in `allowedHosts`. The callback receives one result table on a later turn. Redirects are not followed. |
```

Add this section after the Built-in Helpers table and before "Creating a Custom Helper":

````markdown
### Http.get

```lua
Http.get("https://example.com/todo", function(res)
  if res.status == 200 and res.json ~= nil then
    title = res.json.title
  end
  Flutter.rebuild()
end)
```

`res.status` is the HTTP status, or `0` when no response was received. `res.body` is the raw text. `res.json` is a table when the body is a JSON object or array, and `nil` for invalid JSON and for JSON primitives. `res.error` is a string when the URL was rejected or the transport failed, and `nil` when a response was received, including 4xx and 5xx.

The app passes the allowed hosts. A host outside that set never reaches the network. `http` and `https` are the only schemes. A 3xx response is delivered as-is.
````

- [ ] **Step 2: Run the package checks**

Run from the package root:

```bash
flutter test
flutter analyze
```

Expected: `flutter test` passes `test/lua_push_test.dart` and `test/ludyx_http_helper_test.dart`. `flutter analyze` reports no new issues.

- [ ] **Step 3: Commit**

```bash
git add README.md
git commit -m "docs: describe the Http.get host global"
```

---

## Spec coverage

| Spec requirement | Task |
|---|---|
| `Http.get(url, callback)` returns before the callback | Task 2 (`saw_after`) |
| Result fields `status`, `body`, `json`, `error` | Tasks 2 and 3 |
| JSON object, JSON null, JSON array, non-JSON, JSON primitive, 404 | Tasks 1 and 3 |
| Allowlist, case-insensitive host, scheme, malformed URL, non-string URL | Tasks 2 and 3 |
| Non-function callback prints and does not call the transport | Task 3 |
| Transport failure | Task 3 |
| 302 returned, transport called once, `followRedirects = false` | Tasks 2 and 3 |
| `dispose` drops a late callback and releases the ref | Task 3 |
| `withHttpHelper`, `BaseLudyxHelper.dispose`, `LudyxHelper.dispose` | Task 2 |
| Example allowlist, one-shot request, Loading… / title / Done or Open / Unavailable | Task 4 |
| README row, snippet, allowlist, redirects | Task 5 |
| Headers, POST, bundle reload, assets, authorization header, example widget test, generator packages | Not in this plan |

## Self-review

- No placeholder steps. Every test and the helper source are written out.
- `LudyxHttpResult`, `LudyxHttpTransport`, `withHttpHelper`, and `protectCall` use the same names in Tasks 1 through 5.
- Task 3's `recorder` reads `res.json[1]` only after Task 1 makes list indexes 1-based. Task 3's null field reads `title_nil` only after Task 1 pushes nil.
- `PackageHttpTransport.close` runs only for the client the helper created. Tests pass a `FakeTransport`, so package tests do not open a socket.
