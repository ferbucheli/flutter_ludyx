import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lua_dardo_plus/lua.dart';

void main() {
  test('list indexes start at 1 and null map values become nil', () {
    final ludyx = FlutterLudyx();
    ludyx.state.loadString(r'''
      function probe_list(value)
        return { first = value[1], second = value[2] }
      end

      function probe_map(value)
        return { title_nil = value.title == nil, id = value.id }
      end

      function probe_items(value)
        return {
          first = value.items[1],
          second_nil = value.items[2] == nil,
          third = value.items[3],
        }
      end
    ''');
    ludyx.state.call(0, 0);

    final list = ludyx.callFn<Map>('probe_list', [
      ['a', 'b'],
    ]);
    final map = ludyx.callFn<Map>('probe_map', [
      {'title': null, 'id': 1},
    ]);
    final nested = ludyx.callFn<Map>('probe_items', [
      {
        'items': ['a', null, 'c'],
      },
    ]);

    expect(list['first'], 'a');
    expect(list['second'], 'b');
    expect(map['title_nil'], true);
    expect(map['id'], 1);
    expect(nested['first'], 'a');
    expect(nested['second_nil'], true);
    expect(nested['third'], 'c');
  });

  test('protectCall discards returns and clears the error message', () {
    final state = FlutterLudyx().state;
    state.loadString(r'''
      function ok(a)
        return a
      end

      function boom()
        error('boom')
      end
    ''');
    state.call(0, 0);

    state.getGlobal('ok');
    final ok = LudyxFn(state, state.ref(luaRegistryIndex));
    state.getGlobal('boom');
    final boom = LudyxFn(state, state.ref(luaRegistryIndex));

    try {
      final height = state.getTop();

      expect(ok.protectCall(['kept']), isNull);
      expect(state.getTop(), height);

      expect(boom.protectCall(), contains('boom'));
      expect(state.getTop(), height);
    } finally {
      ok.dispose();
      boom.dispose();
    }
  });
}
