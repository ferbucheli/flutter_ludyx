import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart' as c;

/// Serves example/assets/lua as a signed Ludyx bundle on http://127.0.0.1:8080.
///
/// Edit a .lua file and bring the example back to the foreground. The server
/// rebuilds the zip from the files on each manifest request.
Future<void> main() async {
  final keys = await _DevKeys.load();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8080);
  stdout
    ..writeln('Serving example/assets/lua at http://127.0.0.1:8080')
    ..writeln()
    ..writeln('Stop the running app, then from example/ run:')
    ..writeln()
    ..writeln('fvm flutter run \\')
    ..writeln('  --dart-define=LUDYX_BUNDLE_URL=http://127.0.0.1:8080 \\')
    ..writeln("  --dart-define=LUDYX_PUBLIC_KEY='${keys.publicKey}' \\")
    ..writeln("  --dart-define=LUDYX_AES_KEY='${keys.aesKey}'");

  await for (final request in server) {
    try {
      if (request.uri.path == '/manifest.json') {
        final built = await _build(keys);
        request.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'version': built.version,
              'bundleUrl': '/bundles/bundle.bin',
              'signature': built.signature,
            }),
          );
      } else if (request.uri.path == '/bundles/bundle.bin') {
        final built = await _build(keys);
        request.response
          ..headers.contentType = ContentType.binary
          ..add(built.payload);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
    } catch (error, stack) {
      stderr.writeln('$error\n$stack');
      request.response.statusCode = HttpStatus.internalServerError;
    }
    await request.response.close();
  }
}

class _Built {
  const _Built({
    required this.version,
    required this.signature,
    required this.payload,
  });

  final String version;
  final String signature;
  final List<int> payload;
}

_Built? _cached;

Future<_Built> _build(_DevKeys keys) async {
  final root = Directory('example/assets/lua');
  final archive = Archive();
  final versionBytes = <int>[];
  for (final entity in root.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.lua')) {
      continue;
    }
    var name = entity.path.substring(root.path.length);
    if (name.startsWith('/') || name.startsWith('\\')) {
      name = name.substring(1);
    }
    name = name.replaceAll('\\', '/');
    final bytes = await entity.readAsBytes();
    versionBytes
      ..addAll(utf8.encode(name))
      ..addAll(bytes);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  final version = base64Url
      .encode((await c.Sha256().hash(versionBytes)).bytes)
      .substring(0, 12);
  if (_cached?.version == version) {
    return _cached!;
  }

  final zip = ZipEncoder().encode(archive);
  final box = await c.AesGcm.with256bits().encrypt(zip, secretKey: keys.secret);
  final payload = <int>[...box.nonce, ...box.mac.bytes, ...box.cipherText];
  final signature = await c.Ed25519().sign(payload, keyPair: keys.pair);

  return _cached = _Built(
    version: version,
    signature: base64Encode(signature.bytes),
    payload: payload,
  );
}

class _DevKeys {
  _DevKeys({
    required this.publicKey,
    required this.aesKey,
    required this.pair,
    required this.secret,
  });

  final String publicKey;
  final String aesKey;
  final c.SimpleKeyPair pair;
  final c.SecretKey secret;

  static Future<_DevKeys> load() async {
    final file = File('.dart_tool/ludyx_dev_keys.json');
    if (file.existsSync()) {
      final saved =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final seed = base64Decode(saved['seed']! as String);
      final pair = await c.Ed25519().newKeyPairFromSeed(seed);
      final pub = await pair.extractPublicKey();
      return _DevKeys(
        publicKey: base64Encode(pub.bytes),
        aesKey: saved['aesKey']! as String,
        pair: pair,
        secret: c.SecretKey(base64Decode(saved['aesKey']! as String)),
      );
    }

    final pair = await c.Ed25519().newKeyPair();
    final pub = await pair.extractPublicKey();
    final secret = await c.AesGcm.with256bits().newSecretKey();
    final seed = await pair.extractPrivateKeyBytes();
    final aesKey = base64Encode(await secret.extractBytes());
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({'seed': base64Encode(seed), 'aesKey': aesKey}),
    );
    return _DevKeys(
      publicKey: base64Encode(pub.bytes),
      aesKey: aesKey,
      pair: pair,
      secret: secret,
    );
  }
}
