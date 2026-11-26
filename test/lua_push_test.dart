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
