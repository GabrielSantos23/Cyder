import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every tr() literal has an English entry', () {
    final table = File('lib/i18n.dart').readAsStringSync();
    final call = RegExp(r"\btr\(\s*'((?:[^'\\]|\\.)*)'\s*[,)]");
    final missing = <String>{
      for (final file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) =>
              f.path.endsWith('.dart') && !f.path.endsWith('i18n.dart')))
        for (final m in call.allMatches(file.readAsStringSync()))
          if (!table.contains("'${m[1]}':")) m[1]!,
    };
    expect(missing, isEmpty);
  });
}
