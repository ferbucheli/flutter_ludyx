import 'package:flutter_ludyx/src/common/extensions/lua_extension.dart';
import 'package:lua_dardo_plus/lua.dart';

class LudyxFn(final LuaState state, final int refId) {
  factory LudyxFn.fromState(LuaState state, int absIndex) {
    state.pushValue(absIndex);
    final int refId = state.ref(luaRegistryIndex);
    return LudyxFn(state, refId);
  }

  bool _disposed = false;

  dynamic call([List<Object> args = const []]) {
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

    state.call(args.length, 1);

    final result = state.toDart(-1);
    state.pop(1);

    return result;
  }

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

  void dispose() {
    if (!_disposed) {
      state.unRef(luaRegistryIndex, refId);
      _disposed = true;
    }
  }
}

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
