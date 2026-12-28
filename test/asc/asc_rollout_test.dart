import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:store_cli/asc/asc_client.dart';
import 'package:store_cli/asc/asc_commands.dart';
import 'package:store_cli/asc/asc_jwt.dart';
import 'package:store_cli/cli_exception.dart';
import 'package:store_cli/domain/rollout.dart';
import 'package:store_cli/domain/store_config.dart';
import 'package:store_cli/store_files.dart';
import 'package:test/test.dart';

import '../captured_stdout.dart';
import 'test_keys.dart';

typedef Json = Map<String, dynamic>;
typedef Write = ({String method, String path, Json body});

/// バージョンごとの段階的な公開を覚えておく偽のApp Store Connect。
final class FakeAsc {
  FakeAsc({
    this.versions = const {
      '1.0.1': 'PREPARE_FOR_SUBMISSION',
      '1.0.0': 'READY_FOR_DISTRIBUTION',
    },
    Map<String, String> phased = const {},
    this.phasedGetStatus,
    this.absentPhasedIsNull = false,
  }) : phased = {...phased};

  /// バージョン名 → 状態(新しい順)。リソースのidもバージョン名にする。
  final Map<String, String> versions;

  /// バージョン名 → phasedReleaseState。
  final Map<String, String> phased;

  /// 指定すると、段階的な公開の取得がこのエラーで失敗する。
  final int? phasedGetStatus;

  /// 設定が無いことを、404 ではなく `data: null` で返す。
  final bool absentPhasedIsNull;

  /// true の間、審査提出の作成が500で失敗する。
  bool submissionFails = false;

  final writes = <Write>[];

  List<Write> writesTo(String path) => [
    for (final write in writes)
      if (write.path == path) write,
  ];

  late final http.Client client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/v1/', '');
    if (request.method == 'GET') return _get(path);
    final body = jsonDecode(request.body) as Json;
    writes.add((method: request.method, path: path, body: body));
    return _write(request.method, path, body);
  });

  http.Response _get(String path) {
    final segments = path.split('/');
    return switch (segments) {
      ['apps'] => _list([
        _resource('apps', 'app1', {
          'name': 'サンプル',
          'bundleId': 'com.example.app',
        }),
      ]),
      ['apps', _, 'appInfos'] => _list([]),
      ['apps', _, 'appStoreVersions'] => _list([
        for (final (index, MapEntry(key: name, value: state))
            in versions.entries.indexed)
          _resource('appStoreVersions', name, {
            'versionString': name,
            'appVersionState': state,
            'createdDate': '2026-12-${20 - index}T00:00:00Z',
          }),
      ]),
      ['builds'] => _list([
        _resource('builds', 'b12', {
          'version': '12',
          'processingState': 'VALID',
        }),
      ]),
      ['appStoreVersions', _, 'appStoreVersionLocalizations'] => _list([
        _resource('appStoreVersionLocalizations', 'loc-ja', {'locale': 'ja'}),
      ]),
      ['appStoreVersions', final version, 'appStoreVersionPhasedRelease'] =>
        _phased(version),
      ['reviewSubmissions'] => _list([]),
      _ => throw StateError('想定外の取得: $path'),
    };
  }

  http.Response _phased(String version) => switch ((
    phasedGetStatus,
    phased[version],
  )) {
    (final status?, _) => http.Response('{"errors": []}', status),
    (_, final state?) => _json({
      'data': _resource('appStoreVersionPhasedReleases', 'phased-$version', {
        'phasedReleaseState': state,
        'startDate': '2026-12-01',
        'currentDayNumber': 3,
        'totalPauseDuration': 2,
      }),
    }),
    (_, null) when absentPhasedIsNull => _json({'data': null}),
    _ => http.Response('{"errors": []}', 404),
  };

  http.Response _write(String method, String path, Json body) {
    if (path == 'reviewSubmissions' && submissionFails) {
      return http.Response('{"errors": []}', 500);
    }
    if (path == 'appStoreVersionPhasedReleases') {
      final data = body['data'] as Json;
      final version =
          ((data['relationships'] as Json)['appStoreVersion'] as Json)['data']
              as Json;
      phased[version['id'] as String] =
          (data['attributes'] as Json)['phasedReleaseState'] as String;
    }
    if (method == 'PATCH') return http.Response('', 204);
    return _json({'data': _resource(path, 'new-$path', {})});
  }

  static Json _resource(String type, String id, Json attributes) => {
    'type': type,
    'id': id,
    'attributes': attributes,
  };

  static http.Response _list(List<Json> data) => _json({'data': data});

  static http.Response _json(Json body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  const credentials = AscCredentials(
    keyId: 'KEY',
    issuerId: 'ISSUER',
    privateKeyPem: testPrivateKeyPem,
  );
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('asc_rollout_test');
    File('${root.path}/release-notes/1.0.1.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('不具合を直しました\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  AscCommands commandsFor(FakeAsc asc) => AscCommands(
    AscClient(
      credentials,
      httpClient: asc.client,
      now: () => DateTime.utc(2026, 12, 28),
    ),
    StoreFiles(
      root,
      config: const StoreConfig(
        play: PlayConfig(
          packageName: 'com.example.app',
          languages: ['ja-JP'],
          serviceAccount: 'publisher@example.iam.gserviceaccount.com',
        ),
        asc: AscConfig(bundleId: 'com.example.app', locales: ['ja']),
      ),
    ),
    credentials,
  );

  const phasedPath = 'appStoreVersionPhasedReleases';
  const submittedPath = 'reviewSubmissions/new-reviewSubmissions';

  group('submit', () {
    Future<String> submit(
      FakeAsc asc, {
      bool phased = true,
      bool apply = true,
    }) => captureStdout(
      () => commandsFor(asc).submit(
        versionName: '1.0.1',
        buildNumber: '12',
        apply: apply,
        phased: phased,
      ),
    );

    for (final absentPhasedIsNull in [false, true]) {
      test('--phased は審査へ送る前に段階的な公開を有効にする'
          '(設定なしの応答: ${absentPhasedIsNull ? 'data が null' : '404'})', () async {
        final asc = FakeAsc(absentPhasedIsNull: absentPhasedIsNull);
        await submit(asc);
        final created = asc.writesTo(phasedPath).single;
        expect(created.method, 'POST');
        expect(created.body, {
          'data': {
            'type': 'appStoreVersionPhasedReleases',
            'attributes': {'phasedReleaseState': 'INACTIVE'},
            'relationships': {
              'appStoreVersion': {
                'data': {'type': 'appStoreVersions', 'id': '1.0.1'},
              },
            },
          },
        });
        final paths = [for (final write in asc.writes) write.path];
        expect(paths, contains(submittedPath));
        expect(
          paths.indexOf(phasedPath),
          lessThan(paths.indexOf(submittedPath)),
        );
      });
    }

    test('途中で失敗して再実行しても、二重に作らない', () async {
      final asc = FakeAsc()..submissionFails = true;
      await expectLater(submit(asc), throwsA(isA<AscApiException>()));
      asc.submissionFails = false;
      await submit(asc);
      expect(asc.writesTo(phasedPath), hasLength(1));
      expect(asc.writesTo(submittedPath), hasLength(1));
    });

    test('dry-run は有効にすることを表示し、何も書き込まない', () async {
      final asc = FakeAsc();
      final output = await submit(asc, apply: false);
      expect(output, contains('段階的な公開: 有効にします'));
      expect(asc.writes, isEmpty);
    });

    test('--phased が無ければ、既存の設定は変えずに有効だと表示する', () async {
      final asc = FakeAsc(phased: {'1.0.1': 'INACTIVE'});
      final output = await submit(asc, phased: false);
      expect(output, contains('段階的な公開: すでに有効です(INACTIVE'));
      expect(asc.writesTo(phasedPath), isEmpty);
      expect(asc.writesTo(submittedPath), hasLength(1));
      expect(asc.phased, {'1.0.1': 'INACTIVE'});
    });

    test('--phased が無く設定も無ければ、段階的な公開を作らない', () async {
      final asc = FakeAsc();
      await submit(asc, phased: false);
      expect(asc.writesTo(phasedPath), isEmpty);
      expect(asc.writesTo(submittedPath), hasLength(1));
    });

    test('初めての公開では --phased を断り、何も書き込まない', () async {
      final asc = FakeAsc(versions: {'1.0.1': 'PREPARE_FOR_SUBMISSION'});
      await expectLater(submit(asc), throwsA(isA<CliException>()));
      expect(asc.writes, isEmpty);
    });

    test('設定の取得が404以外で失敗したら、無いとみなさずに止まる', () async {
      final asc = FakeAsc(phasedGetStatus: 403);
      await expectLater(submit(asc), throwsA(isA<AscApiException>()));
      expect(asc.writes, isEmpty);
    });
  });

  group('rollout', () {
    Future<String> rollout(
      FakeAsc asc,
      SharedRolloutAction? action, {
      bool apply = true,
    }) => captureStdout(
      () => commandsFor(asc).rollout(action: action, apply: apply),
    );

    test('公開中のバージョンの段階的な公開を停止する', () async {
      final asc = FakeAsc(phased: {'1.0.1': 'INACTIVE', '1.0.0': 'ACTIVE'});
      await rollout(asc, const PauseRollout());
      final write = asc.writes.single;
      expect(write.method, 'PATCH');
      expect(write.path, '$phasedPath/phased-1.0.0');
      expect(write.body, {
        'data': {
          'type': 'appStoreVersionPhasedReleases',
          'id': 'phased-1.0.0',
          'attributes': {'phasedReleaseState': 'PAUSED'},
        },
      });
    });

    test('dry-run は予定の変化を表示し、何も書き込まない', () async {
      final asc = FakeAsc(phased: {'1.0.0': 'ACTIVE'});
      final output = await rollout(asc, const PauseRollout(), apply: false);
      expect(output, contains('ACTIVE → PAUSED'));
      expect(asc.writes, isEmpty);
    });

    test('すでに停止中なら、何も書き込まずに成功する', () async {
      final asc = FakeAsc(phased: {'1.0.0': 'PAUSED'});
      await rollout(asc, const PauseRollout());
      expect(asc.writes, isEmpty);
    });

    test('操作が無ければ、今の状態を表示するだけ', () async {
      final asc = FakeAsc(phased: {'1.0.0': 'ACTIVE'});
      final output = await rollout(asc, null, apply: false);
      expect(
        output,
        contains('1.0.0 の段階的な公開: ACTIVE / 3日目(全7日) / 開始 2026-12-01'),
      );
      expect(asc.writes, isEmpty);
    });

    test('知らない状態は元の値を見せ、操作は断る', () async {
      final asc = FakeAsc(phased: {'1.0.0': 'SOMETHING_NEW'});
      expect(await rollout(asc, null, apply: false), contains('SOMETHING_NEW'));
      await expectLater(
        rollout(asc, const PauseRollout()),
        throwsA(isA<CliException>()),
      );
      expect(asc.writes, isEmpty);
    });

    test('段階的な公開の設定や公開中のバージョンが無ければ止まる', () async {
      for (final asc in [
        FakeAsc(),
        FakeAsc(versions: {'1.0.1': 'PREPARE_FOR_SUBMISSION'}),
      ]) {
        await expectLater(
          rollout(asc, const PauseRollout()),
          throwsA(isA<CliException>()),
        );
        expect(asc.writes, isEmpty);
      }
    });
  });
}
