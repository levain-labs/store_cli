import 'dart:convert';
import 'dart:io';

import 'package:googleapis/androidpublisher/v3.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:store_cli/cli_exception.dart';
import 'package:store_cli/domain/rollout.dart';
import 'package:store_cli/domain/store_config.dart';
import 'package:store_cli/play/play_commands.dart';
import 'package:store_cli/store_files.dart';
import 'package:test/test.dart';

import '../captured_stdout.dart';

typedef Json = Map<String, dynamic>;

/// 編集(edit)に積んだ変更を、確定したときだけ本番トラックへ移す偽のPlay。
final class FakePlay {
  FakePlay({this.production, this.productionGetStatus});

  /// 確定済みの本番トラック。null は1度も使っていないトラック(取得すると404)。
  List<Json>? production;

  /// 指定すると、本番トラックの取得がこのエラーで失敗する。
  final int? productionGetStatus;

  /// 編集に積まれた本番トラック(確定していなくても残る)。
  List<Json>? staged;
  int commits = 0;
  int validations = 0;
  int discards = 0;

  late final http.Client client = MockClient((request) async {
    final path = request.url.path.split('/com.example.app/').last;
    return switch ((request.method, path)) {
      ('POST', 'edits') => _json({'id': 'e1'}),
      ('GET', 'edits/e1/tracks/internal') => _json({
        'track': 'internal',
        'releases': [
          {
            'name': '1.0.1 (12)',
            'versionCodes': ['12'],
            'status': 'completed',
          },
        ],
      }),
      ('GET', 'edits/e1/tracks/production') => switch (productionGetStatus) {
        final status? => _error(status),
        null when production == null => _error(404),
        null => _json({'track': 'production', 'releases': production}),
      },
      ('PUT', 'edits/e1/tracks/production') => _stage(request.body),
      ('POST', 'edits/e1:validate') => _validate(),
      ('POST', 'edits/e1:commit') => _commit(),
      ('DELETE', 'edits/e1') => _discard(),
      _ => throw StateError('想定外の呼び出し: ${request.method} $path'),
    };
  });

  http.Response _stage(String body) {
    final track = jsonDecode(body) as Json;
    staged = (track['releases'] as List<dynamic>).cast<Json>();
    return _json(track);
  }

  http.Response _validate() {
    validations++;
    return _json({'id': 'e1'});
  }

  http.Response _commit() {
    commits++;
    production = staged;
    return _json({'id': 'e1'});
  }

  http.Response _discard() {
    discards++;
    return http.Response('', 204);
  }

  static const _headers = {'content-type': 'application/json; charset=utf-8'};

  static http.Response _json(Object body) =>
      http.Response(jsonEncode(body), 200, headers: _headers);

  static http.Response _error(int status) => http.Response(
    jsonEncode({
      'error': {'code': status, 'message': 'error $status'},
    }),
    status,
    headers: _headers,
  );
}

Json completed() => {
  'name': '1.0.0',
  'versionCodes': ['10'],
  'status': 'completed',
  'releaseNotes': [
    {'language': 'ja-JP', 'text': '最初のリリース'},
  ],
};

Json rolling({String status = 'inProgress', double? userFraction = 0.1}) => {
  'name': '1.0.0.1',
  'versionCodes': ['11'],
  'status': status,
  'userFraction': ?userFraction,
  'inAppUpdatePriority': 3,
  'countryTargeting': {
    'countries': ['JP'],
  },
  'releaseNotes': [
    {'language': 'ja-JP', 'text': '段階的に公開中'},
  ],
};

Json draft({String versionCode = '9'}) => {
  'name': '下書き',
  'versionCodes': [versionCode],
  'status': 'draft',
};

/// submit が作る 1.0.1 (12) のリリース。
Json submitted(String status, {double? userFraction}) => {
  'name': '1.0.1',
  'versionCodes': ['12'],
  'status': status,
  'userFraction': ?userFraction,
  'releaseNotes': [
    {'language': 'ja-JP', 'text': '不具合を直しました'},
  ],
};

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('play_rollout_test');
    File('${root.path}/release-notes/1.0.1.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('不具合を直しました\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  PlayCommands commandsFor(FakePlay play) => PlayCommands(
    AndroidPublisherApi(play.client),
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
  );

  final tenPercent = PlayInProgress(UserFraction.tryParsePercent('10')!);

  group('submit', () {
    Future<String> submit(
      FakePlay play,
      PlayReleaseStatus status, {
      bool apply = true,
    }) => captureStdout(
      () => commandsFor(play).submit(
        versionName: '1.0.1',
        versionCode: 12,
        apply: apply,
        status: status,
      ),
    );

    test('段階的な公開は、公開済みのリリースを残したまま割合を付けて確定する', () async {
      final play = FakePlay(production: [completed()]);
      final output = await submit(play, tenPercent);
      expect(play.production, [
        submitted('inProgress', userFraction: 0.1),
        completed(),
      ]);
      expect(output, contains('inProgress(10%)'));
    });

    test('dry-run は割合付きでPlayの検査まで通し、確定せずに破棄する', () async {
      final play = FakePlay(production: [completed()]);
      await submit(play, tenPercent, apply: false);
      expect(play.staged, [
        submitted('inProgress', userFraction: 0.1),
        completed(),
      ]);
      expect(play.validations, 1);
      expect(play.commits, 0);
      expect(play.discards, 1);
      expect(play.production, [completed()]);
    });

    test('全員に公開するときは、公開済みのリリースを置き換える', () async {
      final play = FakePlay(production: [completed()]);
      await submit(play, const PlayCompleted());
      expect(play.production, [submitted('completed')]);
    });

    test('新しい段階的な公開は途中のものを置き換え、そのことを表示する', () async {
      final play = FakePlay(production: [rolling(), completed()]);
      final output = await submit(play, tenPercent);
      expect(play.production, [
        submitted('inProgress', userFraction: 0.1),
        completed(),
      ]);
      expect(
        output,
        contains('1.0.0.1 / versionCode 11 / status=inProgress(10%): 置き換えます'),
      );
    });

    test('下書きを作っても途中の段階的な公開は残し、そのことを表示する', () async {
      final play = FakePlay(production: [draft(), rolling(), completed()]);
      final output = await submit(play, const PlayDraft());
      expect(play.production, [submitted('draft'), rolling(), completed()]);
      expect(
        output,
        contains('1.0.0.1 / versionCode 11 / status=inProgress(10%): そのまま残します'),
      );
    });

    test('同じ versionCode の下書きを審査へ送っても重複しない', () async {
      final play = FakePlay(
        production: [
          draft(versionCode: '12'),
          completed(),
        ],
      );
      await submit(play, tenPercent);
      expect(play.production, [
        submitted('inProgress', userFraction: 0.1),
        completed(),
      ]);
    });

    test('段階的な公開の途中の versionCode は出し直さず、何も送らずに止まる', () async {
      for (final live in ['inProgress', 'halted']) {
        final play = FakePlay(
          production: [submitted(live, userFraction: 0.5), completed()],
        );
        for (final status in [
          const PlayDraft(),
          tenPercent,
          const PlayCompleted(),
        ]) {
          await expectLater(
            submit(play, status),
            throwsA(
              isA<CliException>().having(
                (e) => e.message,
                'message',
                contains('play rollout'),
              ),
            ),
          );
        }
        expect(play.staged, isNull);
        expect(play.commits, 0);
      }
    });

    test('全員に公開済みの versionCode は、下書きや段階的な公開に戻さずに止まる', () async {
      for (final status in [const PlayDraft(), tenPercent]) {
        final play = FakePlay(production: [submitted('completed')]);
        await expectLater(
          submit(play, status),
          throwsA(
            isA<CliException>().having(
              (e) => e.message,
              'message',
              contains('全員に公開済み'),
            ),
          ),
        );
        expect(play.staged, isNull);
        expect(play.commits, 0);
      }
    });

    test('本番トラックがまだ無ければ(404)新しいリリースだけを送る', () async {
      final play = FakePlay();
      await submit(play, const PlayDraft());
      expect(play.production, [submitted('draft')]);
    });

    test('本番トラックの取得が404以外で失敗したら、何も送らずに止まる', () async {
      final play = FakePlay(productionGetStatus: 403);
      await expectLater(
        submit(play, const PlayDraft()),
        throwsA(isA<PlayApiException>()),
      );
      expect(play.staged, isNull);
      expect(play.commits, 0);
    });
  });

  group('rollout', () {
    Future<String> rollout(
      FakePlay play,
      RolloutAction? action, {
      bool apply = true,
    }) => captureStdout(
      () => commandsFor(play).rollout(action: action, apply: apply),
    );

    final fiftyPercent = SetPercent(UserFraction.tryParsePercent('50')!);

    test('割合を上げる。状態と割合以外の値と、ほかのリリースは変えない', () async {
      final play = FakePlay(production: [draft(), rolling(), completed()]);
      await rollout(play, fiftyPercent);
      expect(play.production, [
        rolling(userFraction: 0.5),
        draft(),
        completed(),
      ]);
    });

    test('前のリリースと versionCode を共有していても、前のリリースを残す', () async {
      Json sharing(Json release) => {
        ...release,
        'versionCodes': [...release['versionCodes'] as List<String>, '5'],
      };
      final play = FakePlay(
        production: [sharing(rolling()), sharing(completed())],
      );
      await rollout(play, fiftyPercent);
      expect(play.production, [
        sharing(rolling(userFraction: 0.5)),
        sharing(completed()),
      ]);
    });

    test('停止して再開すると、元の割合に戻る', () async {
      final play = FakePlay(production: [rolling(), completed()]);
      await rollout(play, const PauseRollout());
      expect(play.production, [rolling(status: 'halted'), completed()]);
      await rollout(play, const ResumeRollout());
      expect(play.production, [rolling(), completed()]);
    });

    test('完了すると割合が消え、前のリリースを置き換える', () async {
      final play = FakePlay(production: [rolling(), completed()]);
      await rollout(play, const CompleteRollout());
      expect(play.production, [
        rolling(status: 'completed', userFraction: null),
      ]);
    });

    test('すでに停止中なら、何も送らずに成功する', () async {
      final play = FakePlay(
        production: [
          rolling(status: 'halted'),
          completed(),
        ],
      );
      await rollout(play, const PauseRollout());
      expect(play.staged, isNull);
      expect(play.commits, 0);
      expect(play.discards, 1);
    });

    test('dry-run はPlayの検査まで通し、確定しない', () async {
      final play = FakePlay(production: [rolling(), completed()]);
      await rollout(play, fiftyPercent, apply: false);
      expect(play.staged, [rolling(userFraction: 0.5), completed()]);
      expect(play.validations, 1);
      expect(play.commits, 0);
      expect(play.production, [rolling(), completed()]);
    });

    test('操作が無ければ、今の状態を表示するだけ', () async {
      final play = FakePlay(production: [rolling(), completed()]);
      final output = await rollout(play, null, apply: false);
      expect(
        output,
        contains('1.0.0.1 / versionCode 11 / status=inProgress(10%)'),
      );
      expect(play.staged, isNull);
      expect(play.commits, 0);
    });

    test('段階的な公開の途中のリリースが無ければ、何も送らずに止まる', () async {
      final play = FakePlay(production: [draft(), completed()]);
      await expectLater(
        rollout(play, const CompleteRollout()),
        throwsA(isA<CliException>()),
      );
      expect(play.staged, isNull);
      expect(play.commits, 0);
    });

    test('停止したときの割合が分からなければ、再開せずに止まる', () async {
      final play = FakePlay(
        production: [rolling(status: 'halted', userFraction: null)],
      );
      await expectLater(
        rollout(play, const ResumeRollout()),
        throwsA(isA<CliException>()),
      );
      expect(play.staged, isNull);
      expect(play.commits, 0);
    });
  });
}
