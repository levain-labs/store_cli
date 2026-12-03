/// リリースノート(両ストア共通の「このバージョンの変更点」)。
///
/// 正本は `store/release-notes/` のファイルで、Playの `releaseNotes` とASCの
/// `whatsNew` の両方へ同じ文章を流し込む。言語ごとに1ファイル:
///
/// ```
/// release-notes/
/// ├─ 1.0.1.txt         # 先頭の言語(store.yaml の languages / locales の1つ目)だけが読める
/// ├─ ja/1.0.1.txt      # ja-JP(Play)と ja(ASC)の両方が読める
/// └─ en/1.0.1.txt      # en-US(Play・ASC)が読める。en-US/1.0.1.txt があればそちらが先
/// ```
library;

final _versionName = RegExp(r'^\d+\.\d+\.\d+$');

/// バージョン名(Flutterなら `pubspec.yaml` の `version:` の `+` より前。例 `1.0.1`)
/// からリリースノートのファイル名を返す。形式が違えば [FormatException]。
String releaseNotesFileName(String versionName) {
  if (!_versionName.hasMatch(versionName)) {
    throw FormatException('バージョン名は「1.0.1」の形式で指定してください', versionName);
  }
  return '$versionName.txt';
}

/// [language](Playの言語コード・ASCのロケール)のリリースノートを探す
/// `release-notes/` からの相対パスを、先に見る順に返す。
///
/// 1. `<language>/<バージョン名>.txt`(例 `en-US/1.0.1.txt`)
/// 2. `<主言語>/<バージョン名>.txt`(`-` より前。例 `en/1.0.1.txt`)。
///    Play と ASC で言語コードの書き方が違っても(ja-JP / ja)1ファイルで済む
/// 3. [primary](store.yaml の先頭の言語)のときだけ `<バージョン名>.txt`。
///    1言語だけで使っていたときの置き方をそのまま読めるようにする
///
/// バージョン名の形式が違えば [FormatException]。
List<String> releaseNotesPaths(
  String versionName,
  String language, {
  required bool primary,
}) {
  final fileName = releaseNotesFileName(versionName);
  final base = language.split('-').first;
  return [
    '$language/$fileName',
    if (base != language && base.isNotEmpty) '$base/$fileName',
    if (primary) fileName,
  ];
}
