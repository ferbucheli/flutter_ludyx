import 'dart:io';

import 'package:flutter_ludyx/src/bundle/ludyx_cached_bundle.dart';

/// Reads `version` and `scripts/` under [path].
Future<CachedBundle?> readBundleCache(String path) async {
  final versionFile = File('$path/version');
  final scriptsDir = Directory('$path/scripts');
  if (!versionFile.existsSync() || !scriptsDir.existsSync()) {
    return null;
  }

  final scripts = <String, String>{};
  for (final entity in scriptsDir.listSync(recursive: true)) {
    if (entity is! File) {
      continue;
    }
    var relative = entity.path.substring(scriptsDir.path.length);
    if (relative.startsWith('/') || relative.startsWith('\\')) {
      relative = relative.substring(1);
    }
    scripts[relative.replaceAll('\\', '/')] = entity.readAsStringSync();
  }

  return CachedBundle(
    version: versionFile.readAsStringSync(),
    scripts: scripts,
  );
}

/// Writes [bundle] to a staging directory, then swaps it into place.
Future<void> writeBundleCache(String path, CachedBundle bundle) async {
  final staging = Directory('$path/scripts-next');
  if (staging.existsSync()) {
    staging.deleteSync(recursive: true);
  }
  staging.createSync(recursive: true);

  for (final entry in bundle.scripts.entries) {
    final file = File('${staging.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
  }

  final live = Directory('$path/scripts');
  if (live.existsSync()) {
    live.deleteSync(recursive: true);
  }
  staging.renameSync(live.path);
  File('$path/version').writeAsStringSync(bundle.version);
}
