import 'package:flutter_ludyx/src/bundle/ludyx_cached_bundle.dart';

/// Web has no durable file cache. Remote bundles stay in memory for the session.
Future<CachedBundle?> readBundleCache(String path) async => null;

/// Web has no durable file cache. The in-memory scripts remain the active copy.
Future<void> writeBundleCache(String path, CachedBundle bundle) async {}
