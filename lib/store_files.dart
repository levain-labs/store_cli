/// 境界: `store/`(掲載情報の正本)の読み書き。
///
/// ```
/// store/
/// ├─ store.yaml                       # アプリ固有の値(domain/store_config.dart)
/// ├─ play/<language>/{title,short_description,full_description}.txt
/// ├─ play/<language>/images/{icon.png,featureGraphic.png,phoneScreenshots/*.png}
/// ├─ asc/<locale>/{name,subtitle,description,…}.txt
/// ├─ asc/<locale>/screenshots/<画面サイズ種別>/*.png
/// └─ release-notes/[<言語>/]<バージョン名>.txt   # domain/release_notes.dart
/// ```
///
/// `<language>` / `<locale>` は `store.yaml` の値(例: ja-JP / ja)。複数の言語を
/// 書いたときは、言語ごとのディレクトリを同じ形で読み書きする。
///
/// ファイルやディレクトリが無い項目は「このリポジトリでは管理しない」として扱い、
/// 読み取り結果に含めない(ストアの値を誤って空にしないため)。
library;

import 'dart:io';

import 'package:store_cli/cli_exception.dart';
import 'package:store_cli/domain/images.dart';
import 'package:store_cli/domain/listing.dart';
import 'package:store_cli/domain/release_notes.dart';
import 'package:store_cli/domain/store_config.dart';
import 'package:yaml/yaml.dart';

/// アプリ固有の値を置くファイル。`store/` を見つける目印でもある。
const storeConfigFileName = 'store.yaml';

final class StoreFiles {
  StoreFiles(this.root, {required this.config});

  /// `--store-dir` の指定があればそれを、無ければカレントディレクトリから
  /// 上へたどって `store/store.yaml` のあるディレクトリの `store/` を使う。
  /// どちらも `store.yaml` を読んで [config] にする。
  factory StoreFiles.locate({String? storeDir}) {
    if (storeDir != null) return StoreFiles.open(Directory(storeDir));
    var dir = Directory.current.absolute;
    while (true) {
      final store = Directory('${dir.path}/store');
      if (File('${store.path}/$storeConfigFileName').existsSync()) {
        return StoreFiles.open(store);
      }
      final parent = dir.parent;
      if (parent.path == dir.path) {
        throw CliException(
          'store/$storeConfigFileName が見つかりません(カレントディレクトリから上へ探しました)。'
          '--store-dir で store/ の場所を指定してください',
        );
      }
      dir = parent;
    }
  }

  /// `store.yaml` を読んで開く。無い・壊れているときは [CliException]。
  factory StoreFiles.open(Directory root) {
    final file = File('${root.path}/$storeConfigFileName');
    if (!file.existsSync()) {
      throw CliException(
        '${file.path} がありません。'
        'アプリ固有の値(パッケージ名・バンドルID・サービスアカウント・言語)をここに書いてください',
      );
    }
    final Object? parsed;
    try {
      parsed = loadYaml(file.readAsStringSync());
    } on YamlException catch (e) {
      throw CliException('${file.path} を読めません: ${e.message}');
    }
    if (parsed is! Map<Object?, Object?>) {
      throw CliException('${file.path}: 先頭が `play:` / `asc:` の節になっていません');
    }
    try {
      return StoreFiles(root, config: parseStoreConfig(parsed));
    } on FormatException catch (e) {
      throw CliException('${file.path}: ${e.message}');
    }
  }

  final Directory root;

  /// `store.yaml` の値。
  final StoreConfig config;

  /// Google Play の言語コード(`store.yaml` の `play.languages`。先頭が既定)。
  List<String> get playLanguages => config.play.languages;

  /// App Store Connect のロケール(`store.yaml` の `asc.locales`。先頭が既定)。
  List<String> get ascLocales => config.asc.locales;

  Directory _playDir(String language) =>
      Directory('${root.path}/play/$language');
  Directory _ascDir(String locale) => Directory('${root.path}/asc/$locale');

  // ---- テキスト ----

  Map<PlayTextField, String> readPlayText(String language) =>
      _readText(_playDir(language), PlayTextField.values);

  Map<AscTextField, String> readAscText(String locale) =>
      _readText(_ascDir(locale), AscTextField.values);

  /// `pull` の書き出し。ストアに値が無い項目(null)はファイルを作らない。
  /// 書いたファイルのパスを返す。
  List<String> writePlayText(
    String language,
    Map<PlayTextField, String?> values,
  ) => _writeText(_playDir(language), values);

  List<String> writeAscText(String locale, Map<AscTextField, String?> values) =>
      _writeText(_ascDir(locale), values);

  Map<F, String> _readText<F extends TextFieldSpec>(
    Directory dir,
    List<F> fields,
  ) => {
    for (final field in fields)
      if (File('${dir.path}/${field.fileName}') case final file
          when file.existsSync())
        field: normalizeText(file.readAsStringSync()),
  };

  List<String> _writeText<F extends TextFieldSpec>(
    Directory dir,
    Map<F, String?> values,
  ) {
    dir.createSync(recursive: true);
    return [
      for (final MapEntry(key: field, value: value) in values.entries)
        if (value != null)
          (File(
            '${dir.path}/${field.fileName}',
          )..writeAsStringSync('${normalizeText(value)}\n')).path,
    ];
  }

  // ---- 画像 ----

  /// Playの画像。ファイル(1枚の種類)またはディレクトリ(複数枚の種類)が
  /// 無ければ null(管理しない)。
  List<LocalImage>? readPlayImages(String language, PlayImageType type) {
    final base = '${_playDir(language).path}/images/${type.apiName}';
    if (type.isSingle) {
      final file = File('$base.png');
      return file.existsSync()
          ? [
              LocalImage(
                fileName: '${type.apiName}.png',
                bytes: file.readAsBytesSync(),
              ),
            ]
          : null;
    }
    final dir = Directory(base);
    return dir.existsSync() ? _readPngs(dir) : null;
  }

  /// ASCのスクリーンショット。`screenshots/` 直下のディレクトリ名を
  /// 画面サイズ種別(例 `APP_IPHONE_67`)として読む。ディレクトリが無い種別は管理しない。
  Map<String, List<LocalImage>> readAscScreenshots(String locale) {
    final dir = Directory('${_ascDir(locale).path}/screenshots');
    if (!dir.existsSync()) return {};
    final sets = dir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return {
      for (final set in sets)
        set.uri.pathSegments.lastWhere((s) => s.isNotEmpty): _readPngs(set),
    };
  }

  List<LocalImage> _readPngs(Directory dir) {
    final files =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.png'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    return [
      for (final file in files)
        LocalImage(
          fileName: file.uri.pathSegments.last,
          bytes: file.readAsBytesSync(),
        ),
    ];
  }

  // ---- リリースノート ----

  /// Play の全言語のリリースノート(言語 → 本文。store.yaml の順)。
  /// 1言語でも無い・空なら [CliException](一部の言語だけ出すのを防ぐ)。
  Map<String, String> readPlayReleaseNotes(String versionName) =>
      _readReleaseNotes(versionName, playLanguages);

  /// ASC の全ロケールのリリースノート。扱いは [readPlayReleaseNotes] と同じ。
  Map<String, String> readAscReleaseNotes(String versionName) =>
      _readReleaseNotes(versionName, ascLocales);

  Map<String, String> _readReleaseNotes(
    String versionName,
    List<String> languages,
  ) {
    final notes = <String, String>{};
    final missing = <String>[];
    for (final (index, language) in languages.indexed) {
      final List<String> paths;
      try {
        paths = releaseNotesPaths(versionName, language, primary: index == 0);
      } on FormatException catch (e) {
        throw CliException('${e.message}: $versionName');
      }
      final file = [
        for (final path in paths) File('${root.path}/release-notes/$path'),
      ].where((f) => f.existsSync()).firstOrNull;
      if (file == null) {
        missing.add(
          '  - $language: ${paths.map((p) => 'release-notes/$p').join(' / ')} のどれも無い',
        );
        continue;
      }
      final text = normalizeText(file.readAsStringSync());
      if (text.isEmpty) {
        throw CliException('リリースノートが空です: ${file.path}');
      }
      notes[language] = text;
    }
    if (missing.isNotEmpty) {
      throw CliException(
        ['リリースノートがありません($versionName):', ...missing].join('\n'),
      );
    }
    return notes;
  }
}
