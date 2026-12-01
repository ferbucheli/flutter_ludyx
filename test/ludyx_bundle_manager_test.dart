import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_ludyx/flutter_ludyx.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory cache;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('ludyx-bundle-');
    LudyxBundleManager.debugReset();
  });

  tearDown(() {
    if (cache.existsSync()) {
      cache.deleteSync(recursive: true);
    }
  });

  test(
    'a new bundle replaces scripts and is readable through GetView',
    () async {
      final host = await BundleHost.seal({
        'main.lua': '''
        function GetView(name)
          return { component = "text", value = "from-bundle" }
        end
      ''',
      });
      final versions = <String>[];
      final sub = LudyxBundleManager.versions.listen(versions.add);

      final ok = await LudyxBundleManager.syncAndLoad(
        config: host.config(cache.path),
        client: host.client,
      );
      await Future<void>.delayed(Duration.zero);

      expect(ok, isTrue);
      final ludyx = FlutterLudyx()..loadMain();
      expect(ludyx.callFn('GetView', ['/home']), {
        'component': 'text',
        'value': 'from-bundle',
      });
      expect(versions, ['1']);
      expect(File('${cache.path}/version').readAsStringSync(), '1');
      expect(
        File('${cache.path}/scripts/main.lua').readAsStringSync(),
        contains('from-bundle'),
      );
      await sub.cancel();
    },
  );

  test('authorization is sent on the manifest and the bundle', () async {
    final host = await BundleHost.seal({
      'main.lua': 'function GetView() return {} end',
    });
    host.authorization = 'Bearer secret';

    await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    expect(host.authorizations, ['Bearer secret', 'Bearer secret']);
  });

  test('an equal version does not download the bundle again', () async {
    final host = await BundleHost.seal({
      'main.lua': 'function GetView() return {} end',
    });

    await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );
    await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    expect(host.bundleGets, 1);
  });

  test('a bad signature keeps the previous scripts', () async {
    final host = await BundleHost.seal({
      'main.lua': 'function GetView() return { value = "old" } end',
    });
    await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    host.badSignature = true;
    host.version = '2';
    final ok = await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    expect(ok, isTrue);
    expect(LudyxBundleManager.loadMain('main.lua'), contains('old'));
    expect(File('${cache.path}/version').readAsStringSync(), '1');
  });

  test('a corrupt zip keeps the previous scripts', () async {
    final host = await BundleHost.seal({
      'main.lua': 'function GetView() return { value = "old" } end',
    });
    await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    host.corruptZip = true;
    host.version = '2';
    final ok = await LudyxBundleManager.syncAndLoad(
      config: host.config(cache.path),
      client: host.client,
    );

    expect(ok, isTrue);
    expect(LudyxBundleManager.loadMain('main.lua'), contains('old'));
    expect(File('${cache.path}/version').readAsStringSync(), '1');
  });

  test(
    'a failed sync with a warm cache still returns the previous script',
    () async {
      final host = await BundleHost.seal({
        'main.lua': 'function GetView() return { value = "cached" } end',
      });
      await LudyxBundleManager.syncAndLoad(
        config: host.config(cache.path),
        client: host.client,
      );

      LudyxBundleManager.debugReset();
      host.status = 500;
      final ok = await LudyxBundleManager.syncAndLoad(
        config: host.config(cache.path),
        client: host.client,
      );

      expect(ok, isTrue);
      expect(LudyxBundleManager.loadMain('main.lua'), contains('cached'));
    },
  );
}

class BundleHost {
  BundleHost._({
    required this.publicKey,
    required this.aesKey,
    required this.payload,
    required this.signature,
    required this.pair,
    required this.secret,
  });

  final String publicKey;
  final String aesKey;
  final SimpleKeyPair pair;
  final SecretKey secret;
  Uint8List payload;
  String signature;
  String version = '1';
  String authorization = '';
  bool badSignature = false;
  bool corruptZip = false;
  int status = 200;
  int bundleGets = 0;
  final List<String?> authorizations = [];
  Uint8List? _corruptBytes;

  static Future<BundleHost> seal(Map<String, String> files) async {
    final archive = Archive();
    files.forEach((name, content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    final zip = ZipEncoder().encode(archive);
    final aes = AesGcm.with256bits();
    final secret = await aes.newSecretKey();
    final box = await aes.encrypt(zip, secretKey: secret);
    final payload = Uint8List.fromList([
      ...box.nonce,
      ...box.mac.bytes,
      ...box.cipherText,
    ]);
    final ed = Ed25519();
    final pair = await ed.newKeyPair();
    final pub = await pair.extractPublicKey();
    final sig = await ed.sign(payload, keyPair: pair);
    return BundleHost._(
      publicKey: base64Encode(pub.bytes),
      aesKey: base64Encode(await secret.extractBytes()),
      payload: payload,
      signature: base64Encode(sig.bytes),
      pair: pair,
      secret: secret,
    );
  }

  Future<Uint8List> _corruptPayload() async {
    final aes = AesGcm.with256bits();
    final box = await aes.encrypt(List<int>.filled(32, 9), secretKey: secret);
    final bytes = Uint8List.fromList([
      ...box.nonce,
      ...box.mac.bytes,
      ...box.cipherText,
    ]);
    final sig = await Ed25519().sign(bytes, keyPair: pair);
    signature = base64Encode(sig.bytes);
    return bytes;
  }

  LudyxBundleRemoteConfig config(String cachePath) {
    return LudyxBundleRemoteConfig(
      baseUrl: 'https://bundles.test',
      publicKey: publicKey,
      aesKey: aesKey,
      authorization: authorization,
      cachePath: cachePath,
    );
  }

  http.Client get client {
    return MockClient((request) async {
      authorizations.add(request.headers['authorization']);
      if (status != 200) {
        return http.Response('no', status);
      }
      if (request.url.path.endsWith('/manifest.json')) {
        if (corruptZip && _corruptBytes == null) {
          _corruptBytes = await _corruptPayload();
        }
        return http.Response(
          jsonEncode({
            'version': version,
            'bundleUrl': '/bundles/bundle.bin',
            'signature': badSignature
                ? base64Encode(List<int>.filled(64, 7))
                : signature,
          }),
          200,
        );
      }
      bundleGets += 1;
      return http.Response.bytes(corruptZip ? _corruptBytes! : payload, 200);
    });
  }
}
