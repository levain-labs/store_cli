import 'package:store_cli/domain/rollout.dart';
import 'package:test/test.dart';

UserFraction percent(String text) => UserFraction.tryParsePercent(text)!;

Matcher changesTo(String label) => isA<RolloutChange<PlayReleaseStatus>>()
    .having((p) => p.next.label, 'next', label);

Matcher ascChangesTo(AscPhasedState next) =>
    isA<RolloutChange<AscPhasedState>>().having((p) => p.next, 'next', next);

void main() {
  group('UserFraction.tryParsePercent', () {
    test('% を 0〜1 の割合にする(小数も可)', () {
      expect(percent('10').value, 0.1);
      expect(percent('0.5').value, 0.005);
      expect(percent('99.9').value, closeTo(0.999, 1e-12));
    });

    test('0以下・100以上・数でないものは null', () {
      for (final text in ['0', '-5', '100', '150', '', '10%', 'abc', 'NaN']) {
        expect(UserFraction.tryParsePercent(text), isNull, reason: text);
      }
    });

    test('表示に浮動小数点の誤差を出さない', () {
      expect(percent('7').percentLabel, '7%');
      expect(percent('12.5').percentLabel, '12.5%');
    });
  });

  group('PlayReleaseStatus.parse', () {
    String? label(String? status, [double? userFraction]) =>
        PlayReleaseStatus.parse(
          status: status,
          userFraction: userFraction,
        )?.label;

    test('APIの状態と割合を読む', () {
      expect(label('draft'), 'draft');
      expect(label('inProgress', 0.1), 'inProgress(10%)');
      expect(label('halted', 0.1), 'halted(10%)');
      expect(label('halted'), 'halted');
      expect(label('completed'), 'completed');
    });

    test('知らない状態と、割合が使えない inProgress は null', () {
      expect(label('statusUnspecified'), isNull);
      expect(label(null), isNull);
      expect(label('inProgress'), isNull);
      expect(label('inProgress', 1), isNull);
    });
  });

  group('planPlayRollout', () {
    final inProgress = PlayInProgress(percent('10'));
    final halted = PlayHalted(percent('10'));
    const haltedUnknown = PlayHalted(null);

    test('割合の変更は、公開中でも停止中でも公開中(新しい割合)になる', () {
      final action = SetPercent(percent('50'));
      for (final current in [inProgress, halted, haltedUnknown]) {
        expect(
          planPlayRollout(current, action),
          changesTo('inProgress(50%)'),
          reason: current.label,
        );
      }
    });

    test('割合を下げる指定も止めない(Playの検査に任せる)', () {
      expect(
        planPlayRollout(inProgress, SetPercent(percent('5'))),
        changesTo('inProgress(5%)'),
      );
    });

    test('停止と再開は割合を引き継ぐ', () {
      expect(
        planPlayRollout(inProgress, const PauseRollout()),
        changesTo('halted(10%)'),
      );
      expect(
        planPlayRollout(halted, const ResumeRollout()),
        changesTo('inProgress(10%)'),
      );
    });

    test('完了は公開中からも停止中からもできる', () {
      for (final current in [inProgress, halted]) {
        expect(
          planPlayRollout(current, const CompleteRollout()),
          changesTo('completed'),
        );
      }
    });

    test('すでにその状態なら変更なし', () {
      for (final (current, action) in [
        (inProgress, SetPercent(percent('10'))),
        (inProgress, const ResumeRollout()),
        (halted, const PauseRollout()),
      ]) {
        expect(
          planPlayRollout(current, action),
          isA<RolloutUnchanged<PlayReleaseStatus>>(),
          reason: '${current.label} $action',
        );
      }
    });

    test('割合の分からない停止中は再開できず、--percent を案内する', () {
      expect(
        planPlayRollout(haltedUnknown, const ResumeRollout()),
        isA<RolloutRejected<PlayReleaseStatus>>().having(
          (p) => p.reason,
          'reason',
          contains('--percent'),
        ),
      );
    });
  });

  group('keepsExistingRelease', () {
    const draft = PlayDraft();
    const completed = PlayCompleted();
    final inProgress = PlayInProgress(percent('10'));
    final halted = PlayHalted(percent('10'));

    bool keeps(
      PlayReleaseStatus? existing,
      PlayReleaseStatus next, {
      bool keepsDraft = false,
    }) => keepsExistingRelease(existing, next: next, keepsDraft: keepsDraft);

    test('全員に公開済みのリリースは、次が全員に公開されるまで残す', () {
      expect(keeps(completed, draft), isTrue);
      expect(keeps(completed, inProgress), isTrue);
      expect(keeps(completed, halted), isTrue);
      expect(keeps(completed, completed), isFalse);
    });

    test('段階的な公開の途中のリリースは、次が下書きのときだけ残す', () {
      for (final existing in [inProgress, halted]) {
        expect(keeps(existing, draft), isTrue);
        expect(keeps(existing, inProgress), isFalse);
        expect(keeps(existing, completed), isFalse);
      }
    });

    test('下書きを残すかはコマンドが決める', () {
      expect(keeps(draft, completed, keepsDraft: true), isTrue);
      expect(keeps(draft, completed), isFalse);
    });

    test('読めない状態のリリースは黙って外さない', () {
      expect(keeps(null, completed), isTrue);
    });
  });

  group('AscPhasedState.parse', () {
    test('既知の値を読み、知らない値・null・空は unknown', () {
      expect(AscPhasedState.parse('PAUSED'), AscPhasedState.paused);
      for (final raw in ['SOMETHING_NEW', null, '']) {
        expect(AscPhasedState.parse(raw), AscPhasedState.unknown);
      }
    });
  });

  group('planAscRollout', () {
    const pause = PauseRollout();
    const resume = ResumeRollout();
    const complete = CompleteRollout();

    test('停止・再開・完了', () {
      expect(
        planAscRollout(AscPhasedState.active, pause),
        ascChangesTo(AscPhasedState.paused),
      );
      expect(
        planAscRollout(AscPhasedState.paused, resume),
        ascChangesTo(AscPhasedState.active),
      );
      for (final current in [AscPhasedState.active, AscPhasedState.paused]) {
        expect(
          planAscRollout(current, complete),
          ascChangesTo(AscPhasedState.complete),
        );
      }
    });

    test('すでにその状態なら変更なし', () {
      for (final (current, action) in [
        (AscPhasedState.paused, pause),
        (AscPhasedState.active, resume),
        (AscPhasedState.complete, complete),
      ]) {
        expect(
          planAscRollout(current, action),
          isA<RolloutUnchanged<AscPhasedState>>(),
          reason: '$current $action',
        );
      }
    });

    test('公開前・知らない状態はどの操作も、公開済みは停止・再開を断る', () {
      for (final (current, action) in [
        for (final action in [pause, resume, complete]) ...[
          (AscPhasedState.inactive, action),
          (AscPhasedState.unknown, action),
        ],
        (AscPhasedState.complete, pause),
        (AscPhasedState.complete, resume),
      ]) {
        expect(
          planAscRollout(current, action),
          isA<RolloutRejected<AscPhasedState>>(),
          reason: '$current $action',
        );
      }
    });
  });

  group('checkResubmission', () {
    final ten = PlayInProgress(UserFraction.tryParsePercent('10')!);

    test('段階的な公開の途中なら、どの状態へも出し直せない', () {
      for (final existing in [ten, PlayHalted(ten.fraction)]) {
        for (final next in [const PlayDraft(), ten, const PlayCompleted()]) {
          expect(
            checkResubmission(existing, next: next),
            contains('play rollout'),
          );
        }
      }
    });

    test('全員に公開済みなら、全員への公開としてだけ出し直せる', () {
      const existing = PlayCompleted();
      expect(checkResubmission(existing, next: const PlayDraft()), isNotNull);
      expect(checkResubmission(existing, next: ten), isNotNull);
      expect(checkResubmission(existing, next: const PlayCompleted()), isNull);
    });

    test('下書きは出し直せる', () {
      expect(checkResubmission(const PlayDraft(), next: ten), isNull);
    });
  });
}
