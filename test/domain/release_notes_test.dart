import 'package:store_cli/domain/release_notes.dart';
import 'package:test/test.dart';

void main() {
  group('releaseNotesPaths', () {
    test('言語コード → 主言語 → (先頭の言語だけ)直下 の順に探す', () {
      expect(releaseNotesPaths('1.0.1', 'ja-JP', primary: true), [
        'ja-JP/1.0.1.txt',
        'ja/1.0.1.txt',
        '1.0.1.txt',
      ]);
      expect(releaseNotesPaths('1.0.1', 'en-US', primary: false), [
        'en-US/1.0.1.txt',
        'en/1.0.1.txt',
      ]);
    });

    test('「-」の無い言語コードは同じパスを2回出さない', () {
      expect(releaseNotesPaths('1.0.1', 'ja', primary: false), [
        'ja/1.0.1.txt',
      ]);
    });

    test('バージョン名の形式が違えば FormatException', () {
      expect(
        () => releaseNotesPaths('1.0', 'ja', primary: true),
        throwsFormatException,
      );
    });
  });
}
