import 'package:flutter_ludyx/src/bundle/ludyx_bundle_cache_web.dart'
    if (dart.library.io) 'package:flutter_ludyx/src/bundle/ludyx_bundle_cache_io.dart'
    as cache;
import 'package:flutter_ludyx/src/bundle/ludyx_cached_bundle.dart';

export 'package:flutter_ludyx/src/bundle/ludyx_cached_bundle.dart';

/// Reads the bundle at [path], or null when nothing has been stored.
Future<CachedBundle?> readBundleCache(String path) =>
    cache.readBundleCache(path);

/// Replaces the bundle at [path] only after [bundle] is fully written.
Future<void> writeBundleCache(String path, CachedBundle bundle) =>
    cache.writeBundleCache(path, bundle);
