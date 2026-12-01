/// Last good remote bundle stored on disk.
class CachedBundle {
  /// Creates a cached bundle.
  const CachedBundle({required this.version, required this.scripts});

  /// Manifest version that produced [scripts].
  final String version;

  /// Script path to source, such as `main.lua`.
  final Map<String, String> scripts;
}
