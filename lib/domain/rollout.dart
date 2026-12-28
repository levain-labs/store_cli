/// 段階的な公開(Google Play の staged rollout / App Store の phased release)の判断。
///
/// 今の状態と操作から「次の状態」を決めるだけで、APIは呼ばない。割合を増やせるか
/// など、ストアが決める規則はここでは真似しない(Playは `edits.validate` が検査する)。
library;

/// 段階的な公開で届ける利用者の割合。Play の `userFraction` と同じ単位で、
/// 必ず 0 < [value] < 1(100% は「完了」という別の状態)。
extension type const UserFraction._(double value) {
  static UserFraction? tryFrom(double? value) =>
      value != null && value > 0 && value < 1 ? UserFraction._(value) : null;

  /// 「10」「12.5」のような % の文字列を読む。範囲外・数でないものは null。
  static UserFraction? tryParsePercent(String text) {
    final percent = double.tryParse(text);
    return percent == null ? null : tryFrom(percent / 100);
  }

  /// 「12.5%」。0.07 * 100 = 7.000000000000001 のような誤差は見せない。
  String get percentLabel {
    final percent = double.parse((value * 100).toStringAsPrecision(10));
    return '${percent == percent.roundToDouble() ? percent.toInt() : percent}%';
  }
}

// ---- 操作 ----

/// 段階的な公開への操作。
sealed class RolloutAction {
  const RolloutAction();
}

/// 割合を変える(Playだけ。App Storeの割合はAppleが日ごとに決める)。
final class SetPercent extends RolloutAction {
  const SetPercent(this.fraction);

  final UserFraction fraction;
}

/// 両ストアに共通の操作。
sealed class SharedRolloutAction extends RolloutAction {
  const SharedRolloutAction();
}

final class PauseRollout extends SharedRolloutAction {
  const PauseRollout();
}

final class ResumeRollout extends SharedRolloutAction {
  const ResumeRollout();
}

/// 残りの利用者全員に公開する。
final class CompleteRollout extends SharedRolloutAction {
  const CompleteRollout();
}

// ---- 操作の結果 ----

/// 操作の判断の結果。[S] はストアごとの状態の型。
sealed class RolloutPlan<S> {
  const RolloutPlan();
}

final class RolloutChange<S> extends RolloutPlan<S> {
  const RolloutChange(this.next);

  final S next;
}

/// すでにその状態。書き込まずに成功として終える(同じコマンドを再実行できるように)。
final class RolloutUnchanged<S> extends RolloutPlan<S> {
  const RolloutUnchanged();
}

final class RolloutRejected<S> extends RolloutPlan<S> {
  const RolloutRejected(this.reason);

  final String reason;
}

// ---- Google Play ----

/// Playのリリースの状態(`TrackRelease` の `status` と `userFraction` の組)。
sealed class PlayReleaseStatus {
  const PlayReleaseStatus();

  /// APIの値を読む。知らない状態と、割合の無い `inProgress` は null。
  static PlayReleaseStatus? parse({
    required String? status,
    required double? userFraction,
  }) {
    final fraction = UserFraction.tryFrom(userFraction);
    return switch (status) {
      'draft' => const PlayDraft(),
      'inProgress' => fraction == null ? null : PlayInProgress(fraction),
      'halted' => PlayHalted(fraction),
      'completed' => const PlayCompleted(),
      _ => null,
    };
  }

  String get apiName;

  UserFraction? get fraction => null;

  /// 表示用。例「inProgress(10%)」。
  String get label => switch (fraction) {
    final fraction? => '$apiName(${fraction.percentLabel})',
    null => apiName,
  };
}

final class PlayDraft extends PlayReleaseStatus {
  const PlayDraft();

  @override
  String get apiName => 'draft';
}

final class PlayCompleted extends PlayReleaseStatus {
  const PlayCompleted();

  @override
  String get apiName => 'completed';
}

/// 段階的な公開の途中(公開中か停止中)。`play rollout` が操作できる状態。
sealed class PlayRollout extends PlayReleaseStatus {
  const PlayRollout();
}

final class PlayInProgress extends PlayRollout {
  const PlayInProgress(this.fraction);

  @override
  final UserFraction fraction;

  @override
  String get apiName => 'inProgress';
}

final class PlayHalted extends PlayRollout {
  const PlayHalted(this.fraction);

  /// 停止したときの割合。APIが返さなければ null。
  @override
  final UserFraction? fraction;

  @override
  String get apiName => 'halted';
}

RolloutPlan<PlayReleaseStatus> planPlayRollout(
  PlayRollout current,
  RolloutAction action,
) => switch ((current, action)) {
  (PlayInProgress(:final fraction), SetPercent(fraction: final requested))
      when fraction == requested =>
    const RolloutUnchanged(),
  (_, SetPercent(:final fraction)) => RolloutChange(PlayInProgress(fraction)),
  (PlayInProgress(:final fraction), PauseRollout()) => RolloutChange(
    PlayHalted(fraction),
  ),
  (PlayHalted(), PauseRollout()) => const RolloutUnchanged(),
  (PlayInProgress(), ResumeRollout()) => const RolloutUnchanged(),
  (PlayHalted(:final fraction?), ResumeRollout()) => RolloutChange(
    PlayInProgress(fraction),
  ),
  (PlayHalted(), ResumeRollout()) => const RolloutRejected(
    '停止したときの割合が分からないため再開できません。--percent で割合を指定してください',
  ),
  (_, CompleteRollout()) => const RolloutChange(PlayCompleted()),
};

/// 本番トラックに [existing] の状態である versionCode を、`submit` で [next] として
/// 出し直してよいか。問題があればその説明、無ければ null。
///
/// 配信中のリリースを下書きや一部の利用者向けに戻さないため。`edits.validate` は
/// 公開済みのリリースを `inProgress` に戻す変更も通す(2026-12-28に確認)。
String? checkResubmission(
  PlayReleaseStatus? existing, {
  required PlayReleaseStatus next,
}) => switch ((existing, next)) {
  (PlayRollout(), _) =>
    'この versionCode はすでに段階的な公開の途中です。変更は `play rollout` で行ってください',
  (PlayCompleted(), PlayDraft() || PlayRollout()) =>
    'この versionCode はすでに全員に公開済みです。新しい versionCode のビルドを提出してください',
  _ => null,
};

/// 本番トラックの別のリリースが [next] になるとき、[existing] のリリースも
/// 送り直して残すか。
///
/// `tracks.update` はリリースの配列を丸ごと置き換える。配列から外したリリースが
/// どうなるかはGoogleの説明に無いため、配信中のものは明示的に送り直す。
/// 読めない状態(null)のリリースも黙って外さず、残してPlayの検査に任せる。
///
/// 下書きを残すかはコマンドで違う([keepsDraft])。`submit` は新しいリリースで
/// 置き換え、`rollout` は次の版の準備として残す。
bool keepsExistingRelease(
  PlayReleaseStatus? existing, {
  required PlayReleaseStatus next,
  required bool keepsDraft,
}) => switch (existing) {
  PlayCompleted() => next is! PlayCompleted,
  PlayRollout() => next is PlayDraft,
  PlayDraft() => keepsDraft,
  null => true,
};

// ---- App Store Connect ----

/// `appStoreVersionPhasedReleases` の `phasedReleaseState`。
///
/// 知らない値は [unknown] へ倒し、操作しない(`AscState` と同じ方針)。
enum AscPhasedState {
  inactive('INACTIVE'),
  active('ACTIVE'),
  paused('PAUSED'),
  complete('COMPLETE'),
  unknown('');

  const AscPhasedState(this.raw);

  final String raw;

  static AscPhasedState parse(String? raw) => AscPhasedState.values.firstWhere(
    (s) => s != unknown && s.raw == raw,
    orElse: () => unknown,
  );
}

RolloutPlan<AscPhasedState> planAscRollout(
  AscPhasedState current,
  SharedRolloutAction action,
) => switch ((current, action)) {
  (AscPhasedState.inactive, _) => const RolloutRejected(
    '段階的な公開がまだ始まっていません。'
    'App Store Connect でこのバージョンを手動で公開すると始まります',
  ),
  (AscPhasedState.unknown, _) => const RolloutRejected(
    '段階的な公開の状態を読めないため操作しません。App Store Connect で確認してください',
  ),
  (AscPhasedState.active, PauseRollout()) => const RolloutChange(
    AscPhasedState.paused,
  ),
  (AscPhasedState.paused, PauseRollout()) => const RolloutUnchanged(),
  (AscPhasedState.active, ResumeRollout()) => const RolloutUnchanged(),
  (AscPhasedState.paused, ResumeRollout()) => const RolloutChange(
    AscPhasedState.active,
  ),
  (AscPhasedState.active || AscPhasedState.paused, CompleteRollout()) =>
    const RolloutChange(AscPhasedState.complete),
  (AscPhasedState.complete, CompleteRollout()) => const RolloutUnchanged(),
  (AscPhasedState.complete, PauseRollout() || ResumeRollout()) =>
    const RolloutRejected('すでに全員に公開済みのため、停止・再開はできません'),
};
