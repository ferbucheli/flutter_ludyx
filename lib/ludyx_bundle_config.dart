/// `LudyxBundleConfig` used to define config while initialize ludyx itself
sealed class LudyxBundleConfig {}

/// `LudyxBundleRemoteConfig` use when script source is from remote server.
///
/// [cachePath] is the directory that stores the last good unzipped bundle.
/// When it is null, a successful download stays in memory for this process.
class LudyxBundleRemoteConfig({
  required final String baseUrl,
  final String authorization = '',
  required final String publicKey,
  required final String aesKey,

  /// Directory that stores the last good unzipped bundle.
  ///
  /// When null, a successful download stays in memory for this process.
  final String? cachePath,
}) extends LudyxBundleConfig;

/// `LudyxBundleAssetConfig` use when script source is from bundle asset
class LudyxBundleAssetConfig({
  required final String bundlePath,
}) extends LudyxBundleConfig {}
