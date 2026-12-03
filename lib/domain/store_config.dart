/// `store/store.yaml`(アプリ固有の値)の解釈。純関数(ファイルは読まない)。
///
/// CLIのコードにはアプリ固有の値(パッケージ名・バンドルID・サービスアカウント・
/// 言語)を書かず、すべてここを通して受け取る。アプリごとに用意するのは
/// `store/store.yaml` だけでよい。
library;

final class StoreConfig {
  const StoreConfig({required this.play, required this.asc});

  final PlayConfig play;
  final AscConfig asc;
}

final class PlayConfig {
  const PlayConfig({
    required this.packageName,
    required this.languages,
    required this.serviceAccount,
  });

  /// Google Play のパッケージ名(applicationId)。
  final String packageName;

  /// 掲載情報の言語コード(`store/play/<language>/`)。1つ以上・重複なし。
  /// 先頭がリリースノートの既定の言語(`release-notes/<バージョン名>.txt` を読める言語)。
  final List<String> languages;

  /// Play Developer API でなりすますサービスアカウント。
  final String serviceAccount;
}

final class AscConfig {
  const AscConfig({required this.bundleId, required this.locales});

  /// App Store Connect のバンドルID。
  final String bundleId;

  /// 掲載情報のロケール(`store/asc/<locale>/`)。1つ以上・重複なし。
  /// 先頭の扱いは [PlayConfig.languages] と同じ。
  final List<String> locales;
}

/// YAMLを読んだ [Map] から [StoreConfig] を組み立てる。
///
/// 言語は1つなら `language: ja-JP`(`locale: ja`)、複数なら
/// `languages: [ja-JP, en-US]`(`locales: [ja, en-US]`)。どちらか一方だけを書く。
///
/// 足りない・空・文字列でない値は [FormatException](どのキーかを含む)。
/// 知らないキーは無視しない——書き間違い(`packageName` など)が黙って
/// 既定値に落ちるのを防ぐため、こちらも [FormatException] にする。
StoreConfig parseStoreConfig(Map<Object?, Object?> root) {
  final play = _section(root, 'play', const {
    'package_name',
    'language',
    'languages',
    'service_account',
  });
  final asc = _section(root, 'asc', const {'bundle_id', 'locale', 'locales'});
  _rejectUnknownKeys(root, const {'play', 'asc'}, path: '');
  return StoreConfig(
    play: PlayConfig(
      packageName: _string(play, 'package_name', section: 'play'),
      languages: _languages(
        play,
        single: 'language',
        plural: 'languages',
        section: 'play',
      ),
      serviceAccount: _string(play, 'service_account', section: 'play'),
    ),
    asc: AscConfig(
      bundleId: _string(asc, 'bundle_id', section: 'asc'),
      locales: _languages(
        asc,
        single: 'locale',
        plural: 'locales',
        section: 'asc',
      ),
    ),
  );
}

Map<Object?, Object?> _section(
  Map<Object?, Object?> root,
  String name,
  Set<String> knownKeys,
) {
  final value = root[name];
  if (value is! Map<Object?, Object?>) {
    throw FormatException('store.yaml: `$name:` の節がありません');
  }
  _rejectUnknownKeys(value, knownKeys, path: '$name.');
  return value;
}

String _string(
  Map<Object?, Object?> values,
  String key, {
  required String section,
}) {
  final value = values[key];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('store.yaml: `$section.$key` を文字列で指定してください');
  }
  return value.trim();
}

/// `language: x`(1つ)か `languages: [x, y]`(複数)のどちらか一方を読む。
List<String> _languages(
  Map<Object?, Object?> values, {
  required String single,
  required String plural,
  required String section,
}) {
  final hasSingle = values.containsKey(single);
  final hasPlural = values.containsKey(plural);
  if (hasSingle && hasPlural) {
    throw FormatException(
      'store.yaml: `$section.$single` と `$section.$plural` は'
      'どちらか一方だけを書いてください',
    );
  }
  if (!hasPlural) return [_string(values, single, section: section)];
  final list = values[plural];
  if (list is! List<Object?> || list.isEmpty) {
    throw FormatException(
      'store.yaml: `$section.$plural` は1つ以上の文字列のリストで指定してください'
      '(例 [ja-JP, en-US])',
    );
  }
  final result = <String>[];
  for (final item in list) {
    if (item is! String || item.trim().isEmpty) {
      throw FormatException(
        'store.yaml: `$section.$plural` の要素は空でない文字列で指定してください',
      );
    }
    final code = item.trim();
    if (result.contains(code)) {
      throw FormatException('store.yaml: `$section.$plural` に $code が2回あります');
    }
    result.add(code);
  }
  return result;
}

void _rejectUnknownKeys(
  Map<Object?, Object?> map,
  Set<String> known, {
  required String path,
}) {
  for (final key in map.keys) {
    if (!known.contains(key)) {
      throw FormatException(
        'store.yaml: 知らないキー `$path$key`(使えるのは ${known.join(', ')})',
      );
    }
  }
}
