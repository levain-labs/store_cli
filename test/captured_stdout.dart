import 'dart:io';

/// [body] を実行し、その間に標準出力へ書かれた文字列を返す。
Future<String> captureStdout(Future<void> Function() body) async {
  final captured = _CapturedStdout();
  await IOOverrides.runZoned(body, stdout: () => captured);
  return captured.text.toString();
}

final class _CapturedStdout implements Stdout {
  final text = StringBuffer();

  @override
  void writeln([Object? object = '']) => text.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
