import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ludyx/ludyx_bundle_config.dart';
import 'package:flutter_ludyx/src/bundle/ludyx_bundle_cache.dart';
import 'package:http/http.dart' as http;

/// `LudyxBundleManager` help to manage active scripts
class LudyxBundleManager {
  static final Map<String, String> _loadedScripts = {};
  static String? _activeVersion;
  static final StreamController<String> _versions =
      StreamController<String>.broadcast();

  /// Emits a manifest version after a newly downloaded bundle is applied.
  static Stream<String> get versions => _versions.stream;

  /// Clears the in-memory scripts so the next sync can reload a disk cache.
  static void debugReset() {
    _loadedScripts.clear();
    _activeVersion = null;
  }

  /// any scripts loaded will be stored on `loadedScripts`
  static Map<String, String> get loadedScripts =>
      Map.unmodifiable(_loadedScripts);

  static Future<bool> _syncFromAsset({
    required LudyxBundleAssetConfig config,
  }) async {
    final AssetManifest assetManifest = await AssetManifest.loadFromAssetBundle(
      rootBundle,
    );

    final List<String> luaFiles = assetManifest
        .listAssets()
        .where(
          (path) => path.startsWith(config.bundlePath) && path.endsWith('.lua'),
        )
        .toList();

    await Future.wait(
      luaFiles.map((path) async {
        String cleanPath = path.replaceFirst(config.bundlePath, '');
        if (cleanPath.startsWith('/')) {
          cleanPath = cleanPath.replaceFirst('/', '');
        }
        _loadedScripts[cleanPath] = await rootBundle.loadString(path);
      }),
    );

    return true;
  }

  static Future<void> _hydrate(String cachePath) async {
    if (_activeVersion != null || _loadedScripts.isNotEmpty) {
      return;
    }
    final cached = await readBundleCache(cachePath);
    if (cached == null) {
      return;
    }
    _loadedScripts.addAll(cached.scripts);
    _activeVersion = cached.version;
  }

  static Map<String, String> _headers(LudyxBundleRemoteConfig config) {
    if (config.authorization.isEmpty) {
      return const {};
    }
    return {'Authorization': config.authorization};
  }

  static Future<http.Response> _get(
    http.Client? client,
    Uri uri,
    Map<String, String> headers,
  ) {
    if (client == null) {
      return http.get(uri, headers: headers);
    }
    return client.get(uri, headers: headers);
  }

  static Map<String, String> _unzip(List<int> bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final scripts = <String, String>{};
    for (final file in archive) {
      if (!file.isFile) {
        continue;
      }
      scripts[file.name.replaceAll('\\', '/')] = utf8.decode(
        file.content as List<int>,
      );
    }
    if (scripts.isEmpty) {
      throw const FormatException('Bundle zip contained no files');
    }
    return scripts;
  }

  static Future<bool> _syncFromRemote({
    required LudyxBundleRemoteConfig config,
    http.Client? client,
  }) async {
    final cachePath = config.cachePath;
    if (cachePath != null) {
      await _hydrate(cachePath);
    }

    try {
      final headers = _headers(config);
      final manifestUri = Uri.parse('${config.baseUrl}/manifest.json');
      final manifestRes = await _get(client, manifestUri, headers);

      if (manifestRes.statusCode != 200) {
        debugPrint(
          '[BundleManager] No manifest found (HTTP ${manifestRes.statusCode})',
        );
        return _loadedScripts.isNotEmpty;
      }

      final Map<String, dynamic> manifest =
          jsonDecode(manifestRes.body) as Map<String, dynamic>;
      final String version = manifest['version'] as String;
      final String bundlePath = manifest['bundleUrl'] as String;
      final String base64Signature = manifest['signature'] as String;

      if (_activeVersion == version) {
        debugPrint('[BundleManager] Bundle $version is already up to date.');
        return true;
      }

      final bundleUri = Uri.parse('${config.baseUrl}$bundlePath');
      final bundleRes = await _get(client, bundleUri, headers);

      if (bundleRes.statusCode != 200) {
        debugPrint(
          '[BundleManager] Bundle download failed (HTTP ${bundleRes.statusCode})',
        );
        return _loadedScripts.isNotEmpty;
      }

      final Uint8List encryptedPayload = bundleRes.bodyBytes;
      final ed25519 = Ed25519();
      final publicKey = SimplePublicKey(
        base64Decode(config.publicKey),
        type: KeyPairType.ed25519,
      );
      final isValid = await ed25519.verify(
        encryptedPayload,
        signature: Signature(
          base64Decode(base64Signature),
          publicKey: publicKey,
        ),
      );
      if (!isValid) {
        debugPrint('[BundleManager] Signature check failed.');
        return _loadedScripts.isNotEmpty;
      }

      final iv = encryptedPayload.sublist(0, 12);
      final authTag = encryptedPayload.sublist(12, 28);
      final cipherText = encryptedPayload.sublist(28);
      final decryptedBytes = await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: iv, mac: Mac(authTag)),
        secretKey: SecretKey(base64Decode(config.aesKey)),
      );
      final scripts = _unzip(decryptedBytes);

      if (cachePath != null) {
        await writeBundleCache(
          cachePath,
          CachedBundle(version: version, scripts: scripts),
        );
      }

      _loadedScripts
        ..clear()
        ..addAll(scripts);
      _activeVersion = version;
      _versions.add(version);
      debugPrint(
        '[BundleManager] Loaded ${scripts.length} scripts from bundle $version into memory.',
      );
      return true;
    } catch (e, st) {
      debugPrint('[BundleManager] Error syncing bundle: $e\n$st');
      return _loadedScripts.isNotEmpty;
    }
  }

  /// load scripts from given `LudyxBundleConfig`.
  ///
  /// [client] replaces the default HTTP client. Tests pass a fake client.
  static Future<bool> syncAndLoad({
    required LudyxBundleConfig config,
    http.Client? client,
  }) async {
    return switch (config) {
      LudyxBundleRemoteConfig() => _syncFromRemote(
        config: config,
        client: client,
      ),
      LudyxBundleAssetConfig() => _syncFromAsset(config: config),
    };
  }

  /// used internally to resolve `require` import inside the script
  static String? load(String module) {
    final rpath = module.replaceAll('.', '/');
    String path = '$rpath.lua';
    if (!loadedScripts.containsKey(path)) {
      path = '$rpath/init.lua';
    }

    return loadedScripts[path];
  }

  /// used internally to load main entrypoint of the script
  static String loadMain(String path) {
    return _loadedScripts[path]!;
  }
}
