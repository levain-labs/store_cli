import 'dart:io';

import 'package:store_cli/cli_exception.dart';
import 'package:store_cli/domain/images.dart';
import 'package:store_cli/domain/listing.dart';
import 'package:store_cli/domain/store_config.dart';
import 'package:store_cli/store_files.dart';
import 'package:test/test.dart';

const testConfig = StoreConfig(
  play: PlayConfig(
    packageName: 'jp.example.app',
    languages: ['ja-JP'],
    serviceAccount: 'publisher@example.iam.gserviceaccount.com',
  ),
  asc: AscConfig(bundleId: 'jp.example.app', locales: ['ja']),
);

void main() {
  late Directory root;
  late StoreFiles files;

  setUp(() {
    root = Directory.systemTemp.createTempSync('store_files_test');
    files = StoreFiles(root, config: testConfig);
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('pull で書いたものを読み直すと同じ値(ストアに無い項目はファイルを作らない)', () {
    files.writePlayText('ja-JP', {
      PlayTextField.title: 'サンプルアプリ',
      PlayTextField.shortDescription: null,
    });
    expect(files.readPlayText('ja-JP'), {PlayTextField.title: 'サンプルアプリ'});
    expect(
      File('${root.path}/play/ja-JP/title.txt').readAsStringSync(),
      'サンプルアプリ\n',
      reason: 'エディタで開いても差分にならないよう末尾に改行を1つ付ける',
    );
  });

  test('ASCのテキストは asc/ja/ 配下', () {
    files.writeAscText('ja', {AscTextField.keywords: '食品表示,ラベル'});
    expect(File('${root.path}/asc/ja/keywords.txt').existsSync(), isTrue);
    expect(files.readAscText('ja'), {AscTextField.keywords: '食品表示,ラベル'});
  });

  test('画像のファイル・ディレクトリが無い種類は null(管理しない)', () {
    expect(files.readPlayImages('ja-JP', PlayImageType.icon), isNull);
    expect(
      files.readPlayImages('ja-JP', PlayImageType.phoneScreenshots),
      isNull,
    );
  });

  test('スクリーンショットはファイル名順、PNG以外は無視', () {
    final dir = Directory('${root.path}/play/ja-JP/images/phoneScreenshots')
      ..createSync(recursive: true);
    for (final name in ['02.png', '01.png', 'memo.txt']) {
      File('${dir.path}/$name').writeAsBytesSync([1]);
    }
    expect(
      files
          .readPlayImages('ja-JP', PlayImageType.phoneScreenshots)!
          .map((i) => i.fileName),
      ['01.png', '02.png'],
    );
  });

  test('ASCのスクリーンショットはディレクトリ名を画面サイズ種別として読む', () {
    final dir = Directory('${root.path}/asc/ja/screenshots/APP_IPHONE_67')
      ..createSync(recursive: true);
    File('${dir.path}/01.png').writeAsBytesSync([1]);
    expect(files.readAscScreenshots('ja').keys, ['APP_IPHONE_67']);
  });

  group('リリースノート', () {
    void write(String path, String text) =>
        File('${root.path}/release-notes/$path')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);

    test('1言語なら release-notes/<バージョン名>.txt を読む', () {
      write('1.0.1.txt', '不具合を直しました\n');
      expect(files.readPlayReleaseNotes('1.0.1'), {'ja-JP': '不具合を直しました'});
      expect(files.readAscReleaseNotes('1.0.1'), {'ja': '不具合を直しました'});
    });

    test('複数言語は言語ごとのディレクトリから読み、Play と ASC で1ファイルを共有できる', () {
      final multi = StoreFiles(
        root,
        config: const StoreConfig(
          play: PlayConfig(
            packageName: 'jp.example.app',
            languages: ['ja-JP', 'en-US'],
            serviceAccount: 'publisher@example.iam.gserviceaccount.com',
          ),
          asc: AscConfig(bundleId: 'jp.example.app', locales: ['ja', 'en-US']),
        ),
      );
      write('1.0.1.txt', '不具合を直しました\n');
      write('en/1.0.1.txt', 'Bug fixes\n');
      expect(multi.readPlayReleaseNotes('1.0.1'), {
        'ja-JP': '不具合を直しました',
        'en-US': 'Bug fixes',
      });
      expect(multi.readAscReleaseNotes('1.0.1'), {
        'ja': '不具合を直しました',
        'en-US': 'Bug fixes',
      });

      write('en-US/1.0.1.txt', 'Bug fixes (US)\n');
      expect(
        multi.readPlayReleaseNotes('1.0.1')['en-US'],
        'Bug fixes (US)',
        reason: '言語コードどおりのディレクトリが主言語のディレクトリより先',
      );
    });

    test('2つ目以降の言語は release-notes/<バージョン名>.txt を読まない(足りない言語を名指しで止める)', () {
      final multi = StoreFiles(
        root,
        config: const StoreConfig(
          play: PlayConfig(
            packageName: 'jp.example.app',
            languages: ['ja-JP', 'en-US'],
            serviceAccount: 'publisher@example.iam.gserviceaccount.com',
          ),
          asc: AscConfig(bundleId: 'jp.example.app', locales: ['ja']),
        ),
      );
      write('1.0.1.txt', '不具合を直しました\n');
      expect(
        () => multi.readPlayReleaseNotes('1.0.1'),
        throwsA(
          isA<CliException>().having(
            (e) => e.message,
            'message',
            allOf(contains('en-US'), isNot(contains('ja-JP'))),
          ),
        ),
      );
    });

    test('無い・空・バージョン名の形式違いは利用者向けのエラー', () {
      expect(
        () => files.readPlayReleaseNotes('1.0.1'),
        throwsA(isA<CliException>()),
      );
      write('1.0.2.txt', '\n');
      expect(
        () => files.readPlayReleaseNotes('1.0.2'),
        throwsA(isA<CliException>()),
      );
      expect(
        () => files.readPlayReleaseNotes('1.0'),
        throwsA(isA<CliException>()),
      );
    });
  });

  group('store.yaml', () {
    test('open は store.yaml を読んで config にする', () {
      File('${root.path}/store.yaml').writeAsStringSync('''
play:
  package_name: jp.example.app
  language: en-US
  service_account: publisher@example.iam.gserviceaccount.com
asc:
  bundle_id: jp.example.ios
  locale: en-US
''');
      final opened = StoreFiles.open(root);
      expect(opened.config.play.packageName, 'jp.example.app');
      expect(opened.playLanguages, ['en-US']);
      expect(opened.ascLocales, ['en-US']);
      opened.writePlayText('en-US', {PlayTextField.title: 'Example'});
      expect(
        File('${root.path}/play/en-US/title.txt').existsSync(),
        isTrue,
        reason: 'テキストの置き場は store.yaml の言語で決まる',
      );
    });

    test('store.yaml が無い・壊れている・知らないキーは CliException', () {
      expect(() => StoreFiles.open(root), throwsA(isA<CliException>()));
      File('${root.path}/store.yaml').writeAsStringSync('play: [\n');
      expect(() => StoreFiles.open(root), throwsA(isA<CliException>()));
      File('${root.path}/store.yaml').writeAsStringSync('''
play:
  packageName: jp.example.app
asc:
  bundle_id: x
  locale: ja
''');
      expect(
        () => StoreFiles.open(root),
        throwsA(
          isA<CliException>().having(
            (e) => e.message,
            'message',
            contains('play.packageName'),
          ),
        ),
      );
    });
  });
}
