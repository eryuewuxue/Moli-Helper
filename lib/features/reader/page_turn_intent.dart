/// Single-entry page-turn intent gate (1.0.28, 豆包治本方案).
///
/// Every turn request — tap, volume key, auto-turn, keyboard,
/// menu buttons, swipe-commit — enters through one gate and is
/// converted ONCE into an absolute target page. A duplicate
/// delivery of the same intent id returns the already-computed
/// absolute target and is marked not accepted, so processing it
/// again can never advance another page (the old relative
/// `pending + direction` retarget turned any second delivery
/// into exactly one extra page).
///
/// [generation] is the 代次令牌: mode switches / cancels bump it,
/// and any async continuation captured under an older generation
/// must discard itself instead of applying a page.
class PageTurnIntentGate {
  int _generation = 0;
  final Set<int> _handledIds = {};
  int? _desiredTarget;

  int get generation => _generation;

  /// Absolute page the latest accepted intent aims at, if any.
  int? get desiredTarget => _desiredTarget;

  /// Invalidate every in-flight continuation and forget the
  /// desired target (mode switch / cancel / chapter jump).
  int bumpGeneration() {
    _generation++;
    _desiredTarget = null;
    return _generation;
  }

  bool isCurrent(int generation) => generation == _generation;

  /// Submit one intent. [settledPage] is the last settled page
  /// index, [pendingTarget] the in-flight animation's absolute
  /// target (null when idle), [totalPages] the page count in the
  /// current window. Returns whether the intent was accepted,
  /// the absolute target page, and whether it crosses the window
  /// edge (chapter crossing is the caller's job).
  ({bool accepted, int target, bool crossing}) submit({
    required int intentId,
    required int direction,
    required int settledPage,
    required int? pendingTarget,
    required int totalPages,
    bool hasBacklog = false,
  }) {
    if (_handledIds.contains(intentId)) {
      // Duplicate delivery: idempotent, no-op — even after
      // settle or a generation bump (handled ids never revive).
      return (
        accepted: false,
        target: _desiredTarget ?? settledPage,
        crossing: false,
      );
    }
    _handledIds.add(intentId);
    if (_handledIds.length > 64) _handledIds.remove(_handledIds.first);
    final dir = direction > 0 ? 1 : -1;
    // 1.0.30: desiredTarget is the base. While credits wait out
    // a chapter fetch/transition pendingTarget is null, so the
    // old base (settledPage) gave every waiting tap the SAME
    // absolute target; the drain's cross-chapter conversion then
    // re-expanded them into one relative step each — N taps
    // banked during the wait played out as N pages after
    // landing. With desired as base, waiting taps aim at
    // strictly increasing absolute targets and the drain can
    // drop all but the newest cross-chapter credit.
    // 1.0.31 fail-closed: desiredTarget is only a valid base
    // while work that will consume it exists (in-flight
    // animation or queued credits / chapter wait). With
    // neither, a desired target that differs from the settled
    // page is stale — left behind by a bypass page change
    // (swipe settle, corner/boundary finish, jump) that never
    // called settled() — and basing on it turns one tap into
    // a multi-page leap to stale+direction. Ignore and forget
    // it; this tap aims exactly one page from settled.
    if (pendingTarget == null && !hasBacklog) {
      _desiredTarget = null;
    }
    final base = _desiredTarget ?? pendingTarget ?? settledPage;
    final target = base + dir;
    _desiredTarget = target;
    return (
      accepted: true,
      target: target,
      crossing: target < 0 || target >= totalPages,
    );
  }

  /// A turn settled on [page]: the desired target is reached, so
  /// a later duplicate of an old intent cannot resurrect it.
  void settled(int page) {
    if (_desiredTarget == page) _desiredTarget = null;
  }

  /// Forget the desired target without a generation bump: the
  /// credits that aimed at it expired or were dropped (TTL /
  /// cross-chapter dedup / chapter landing), so the next intent
  /// must base itself on the settled page again instead of
  /// skipping past a target nobody will consume.
  void clearDesiredTarget() {
    _desiredTarget = null;
  }
}
