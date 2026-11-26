// ignore_for_file: public_member_api_docs

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_ludyx/src/common/extensions/lua_extension.dart';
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
