# Http helper for Ludyx

Date: 2026-11-25
Status: draft, awaiting review
Package: `flutter_ludyx` 0.0.7

## Problem

Downloaded Lua can change what a screen shows and what a tap does. It cannot perform the call that real behavior depends on. The host globals today are `require`, `print`, `Navigator.pushNamed`, `Navigator.pop`, and `Flutter.rebuild`. `io` and `os` stay removed.

`lua_dardo_plus` runs a function called from Lua through synchronous `LuaState.call`. `callAsync` applies only when Dart invokes that top-level function. A view that calls `Http.get` cannot await a `Future` inside the script. The host function must return immediately and deliver the response later by calling a Lua function, the same way `LudyxFn` delivers `onClick`.

## Decision

Add `Http.get(url, callback)` as a sandboxed host global.

- The callback receives one result table.
- The helper allows `http` and `https` only, and only hosts named by the app.
- Redirects are not followed.
- The example home screen loads one remote todo and branches its copy on the result.

Headers, `POST`, bundle reload, and changes to `flutter_ludyx_annotations` or `flutter_ludyx_generator` are out of this slice. `Http` is a host global, same as `Navigator`.

## Lua API

```lua
Http.get(url, function(res)
  -- res.status, res.body, res.json, res.error
end)
```

`url` is a string. `callback` is a function and is required. The Dart function returns immediately. The callback runs later, on the same isolate, with one argument:

| Field | Type | Value |
|---|---|---|
| `status` | number | HTTP status. `0` when no response was received. |
| `body` | string | Response body. Empty string when no response was received. |
| `json` | table or nil | Present when the body decodes as a JSON object or JSON array. `nil` for invalid JSON and for JSON primitives (`null`, numbers, strings, booleans). |
| `error` | string or nil | Set when the request was rejected or failed in transport. `nil` when a response was received, including 4xx and 5xx. |

Rejection reasons that set `error` and do not touch the network:

- `url` is not a string, or the callback is not a function.
- The URL does not parse.
- The scheme is not `http` or `https`.
- The host is not in the allowlist. Comparison is case-insensitive and exact. No wildcard and no subdomain implied by a parent host.

A transport failure (DNS, connection, timeout) uses the same shape: `status = 0`, `body = ""`, `json = nil`, `error` set to the failure message.

## Host API

New file `lib/src/helper/ludyx_http_helper.dart`.

```dart
class LudyxHttpHelper extends BaseLudyxHelper {
  LudyxHttpHelper(
    FlutterLudyx ludyx, {
    required Set<String> allowedHosts,
    LudyxHttpTransport? transport,
  });
}
```

A null `transport` uses `PackageHttpTransport`.

`allowedHosts` holds hostnames such as `jsonplaceholder.typicode.com`. An empty set rejects every request.

```dart
abstract interface class LudyxHttpTransport {
  Future<LudyxHttpResult> get(Uri uri);
}

class LudyxHttpResult {
  final int status;
  final String body;
}
```

`PackageHttpTransport` uses `package:http`. It sends `GET` with `followRedirects` set to false and returns the first response, including 301 and 302. Tests pass a fake transport and do not open a socket.

`LudyxHelper.withHttpHelper` takes the same `allowedHosts` and an optional `transport`, stores the helper, and returns `this` for chaining. `LudyxHelper.setup` is unchanged aside from running the new helper with the others.

## Callback lifecycle

`BaseLudyxHelper` gains `void dispose() {}`. `LudyxHelper.dispose()` calls `dispose` on every registered helper. The example keeps the `LudyxHelper` instance and calls `dispose` from `BaseScreen.dispose`.

On `Http.get`:

1. If `callback` is not a function, `debugPrint` the misuse and return `0`. There is no function to call.
2. Validate `url` and the parsed scheme and host. On failure, keep the callback and deliver an error result. Do not call the transport.
3. Keep the Lua function in the registry, using the same ref pattern as `LudyxFn`.
4. Start `transport.get`. Return `0` before the callback runs.
5. Deliver every result, including the validation errors from step 2, on a later turn. `Http.get` must return before the Lua callback runs, so the call is not re-entered while `GetView` is still on the stack.
6. When a result is ready, if this helper has been disposed, drop the result and release the registry ref.
7. Otherwise push the result table and invoke the function with `pCall(1, 0, 0)`.
8. If `pCall` reports an error, `debugPrint` the message and pop it. The error must not escape onto the Flutter error zone.
9. Release the registry ref after the callback returns or fails.

Two in-flight requests keep two refs. `dispose` makes every later completion a no-op.

## Pushing the result table

The callback argument is built in Dart and pushed with the existing `LuaFnExtension.push`. Two gaps in that extension block JSON:

- The extension is on `Object`, so a `null` map value cannot be pushed. JSON `null` must become Lua nil. Move the extension to `Object?` and map `null` to `pushNil`.
- `List` is pushed through `asMap()`, which uses 0-based keys. Lua sequences start at 1, so a JSON array would not be readable as `res.json[1]`. Push a list as a Lua sequence with indices `1..length`.

Nested maps, lists, and nulls use the same rules. JSON object keys are strings. This change is limited to `lib/src/common/types/lua_fn.dart`.

`res.json` is set only for a decoded `Map` or `List`. Decoding does not depend on the `Content-Type` header.

## Example

`example/lib/main.dart` registers the helper with `allowedHosts: {'jsonplaceholder.typicode.com'}`.

`example/assets/lua/view/home.lua` requests `https://jsonplaceholder.typicode.com/todos/1` once per Lua state. A module-level `started` flag prevents `Flutter.rebuild` from sending the request again. `require` caches the module, so that flag survives rebuilds of the same screen.

Copy on screen:

| Moment | What the screen shows |
|---|---|
| Before the callback | `Loading…` |
| Status 200 and `res.json` is a table | `res.json.title`, then `Done` when `res.json.completed` is true, otherwise `Open` |
| Any other result | `Unavailable` |

The counter and the navigation button stay. The generator output is not regenerated for this slice.

## Tests

Add `test/ludyx_http_helper_test.dart`. This is the package's first test. Load the script through `FlutterLudyx.state.loadString` so the test does not need `LudyxBundleManager`.

Use a fake transport backed by a `Completer` where the test needs to dispose mid-request.

| Case | Expected |
|---|---|
| 200 with `{"title":"hello","completed":false}` | Callback sees `status == 200`, `json.title == "hello"`, `json.completed == false`, `error == nil` |
| 200 with `{"title":null}` | `json.title` is nil |
| 200 with `["a","b"]` | `json[1] == "a"` and `json[2] == "b"` |
| 200 with `not-json` | `json` is nil, `body == "not-json"` |
| 200 with `42` | `json` is nil, `body == "42"` |
| 404 with a JSON object | `status == 404`, `json` is set, `error` is nil |
| Transport throws | `status == 0`, `error` is the message, `json` is nil |
| Host not in the allowlist | Callback receives `error`, transport `get` is not called |
| Scheme `file` | Same as a blocked host |
| Malformed URL | Callback receives `error`, transport `get` is not called |
| `url` is not a string | Callback receives `error`, transport `get` is not called |
| Callback is not a function | `debugPrint` only. Transport `get` is not called |
| Transport returns 302 | Callback sees `status == 302`. The transport was called once |
| `dispose` before the completer finishes | The Lua callback does not run |

## Documentation

Add `withHttpHelper` to the helper table in `README.md`, with the `Http.get` snippet, the result fields, and the allowlist requirement. State that redirects are not followed.

Match the file header used by the other helpers (`ignore_for_file: public_member_api_docs`) so the new public types follow the current package style.

## Files

- `lib/src/helper/ludyx_http_helper.dart` (new)
- `lib/src/helper/base_ludyx_helper.dart` (`dispose`)
- `lib/src/helper/ludyx_helper.dart` (`withHttpHelper`, `dispose`)
- `lib/src/common/types/lua_fn.dart` (null and 1-based list push)
- `example/lib/main.dart`
- `example/assets/lua/view/home.lua`
- `test/ludyx_http_helper_test.dart` (new)
- `README.md`

## Out of scope

- Request headers, query builders, `POST`, and request bodies.
- Following redirects, cookies, and caching.
- Reloading a running Lua state when a new bundle arrives.
- Assets inside the bundle.
- Sending `LudyxBundleRemoteConfig.authorization`.
- The stock `example/test/widget_test.dart`, which still expects the default Flutter counter.
- Editing `flutter_ludyx_annotations` or `flutter_ludyx_generator`.

## Done when

- The tests above pass with `flutter test`.
- `flutter analyze` reports no new issues.
- The example home screen issues one GET to the allowlisted host and updates its text from the callback without a second request on rebuild.
