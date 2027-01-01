import 'package:beachiq/data/models/sea_condition.dart';
import 'package:beachiq/data/models/weather_condition.dart';

import 'swim_suitability.dart';
import 'wave_shore_relation.dart';

/// What a [ForecastAlert] is about.
enum ForecastAlertType { wind, waves, clouds, rain, current }

/// How urgent a [ForecastAlert] is.
///
/// [moderate] covers a fast rise or crossing the first (cautionary)
/// threshold; [high] covers crossing the second, more severe threshold —
/// the same two-tier shape [scoreSwimSuitability] uses for
/// [SwimSuitabilityLevel.caution]/[SwimSuitabilityLevel.poor].
enum ForecastAlertSeverity { moderate, high }

/// A single heads-up window produced by [buildForecastAlerts], e.g. "Wind
/// picks up between 10:00 and 11:00." or, when the window isn't on `now`'s
/// calendar day (issue #252 — e.g. an evening session where the only
/// windows left are tomorrow's), "Clouds moving in tomorrow around 14:00,
/// sky will close in by 16:00.".
class ForecastAlert {
  const ForecastAlert({
    required this.type,
    required this.start,
    required this.end,
    required this.severity,
    required this.message,
  });

  /// What kind of alert this is.
  final ForecastAlertType type;

  /// When the underlying trend/crossing starts (the reading right before
  /// the rule first fired in this window).
  final DateTime start;

  /// When the underlying trend/crossing was last observed to still hold in
  /// this window (the last contiguous hour the rule fired for).
  final DateTime end;

  final ForecastAlertSeverity severity;

  /// A single ready-to-show line. Plain English today; a future
  /// localization pass can wrap/replace this without touching the rules
  /// above, since the rule evaluation and the wording are kept separate
  /// here.
  final String message;
}

// --- Rule constants -------------------------------------------------------
//
// Threshold *crossing* values (the "or crossing the X/Y threshold" half of
// the wind/waves/rain rules) are deliberately NOT redefined here: they are
// imported from `swim_suitability.dart` (`moderateWindSpeedKmh`,
// `highWindSpeedKmh`, `moderateWaveHeightM`, `highWaveHeightM`,
// `moderateRainChancePercent`, `highRainChancePercent`) so this file and the
// swim-suitability scoring never disagree about what "windy" or "rough"
// means.
//
// The *rise* thresholds below are new to this rule set (there is no
// equivalent in `swim_suitability.dart`, which only ever looks at a single
// snapshot, never a trend) and so are defined once, here.

/// Wind rise rule: alert when wind speed climbs by at least this much within
/// a 2-hour window (the current hour vs. either the previous hour or the one
/// before that), not just a single-hour jump.
const windRiseThresholdKmh = 10.0;

/// Wave rise rule: alert when wave height climbs by at least this much from
/// one hourly reading to the next.
const waveRiseThresholdM = 0.3;

/// Current rise rule: alert when ocean current speed climbs by at least
/// this much within a 2-hour window (same two-hour lookback as the wind
/// rule below). Coastal current speeds are generally much lower than wind
/// speeds — rarely more than a few km/h even in strong conditions — so
/// this is set well below [windRiseThresholdKmh] rather than reusing it.
/// `swim_suitability.dart` has no current-speed threshold to reuse (it
/// doesn't score current at all), so this is defined fresh, same as the
/// other rise thresholds above.
const currentRiseThresholdKmh = 2.0;

/// How old the hourly entry [buildNextHourNote] anchors "the current hour"
/// to may be before that note is suppressed instead of built from stale
/// data. Hourly data covering `now` should normally have an entry within
/// the last hour; a larger gap means the cached weather/marine data is
/// stale (e.g. the app was backgrounded for a while), and a "Next hour"
/// label built from it would describe a transition that already happened,
/// not what is about to happen.
const _maxCurrentHourStaleness = Duration(hours: 1);

// --- Public API -------------------------------------------------------------

/// Builds human-readable forecast heads-ups from hourly weather and sea
/// data: wind picking up, waves rising, clouds moving in, or rain chance
/// climbing.
///
/// Pure function: no I/O, no global clock — [now] defaults to
/// `DateTime.now()` but passing it explicitly (as every test here does)
/// makes the result fully deterministic.
///
/// Only hours strictly after [now] can start/extend an alert window; a
/// transition that already happened before [now] is not reported. An hour
/// with a `null` value for the field a rule cares about is skipped for that
/// rule rather than treated as `0`/`false` — see each private `_evaluate*`
/// function below.
///
/// Adjacent hours that trigger the same rule are merged into a single
/// window (e.g. a rise spanning hours 10, 11 and 12 is one alert, not
/// three) rather than emitted one per hour.
///
/// Resolution note: this only ever looks at the hourly series ([weather]
/// and [sea] are both hourly-resolution). Open-Meteo also offers a
/// `minutely_15` forecast for some variables, which could give tighter
/// alert windows (e.g. "between 10:15 and 10:45") in a future revision —
/// not implemented here, hourly is the baseline.
///
/// Current rule scope: the owner's 2026-10-01 update to issue #168 asks for
/// a current alert when the current "turns `awayFromShore`" OR its speed
/// rises by a documented threshold. Both halves are implemented: the
/// speed-rise rule compares [SeaHourly.currentVelocity] hour-to-hour, and
/// the direction rule (issue #490) classifies [SeaHourly.currentDirection]
/// with [classifyDirection] against the optional [seawardBearingDegrees] —
/// the same shore-relative classifier issue #164 added — and fires on the
/// transition into [ShoreRelation.awayFromShore]. A `null`
/// [seawardBearingDegrees] (no beach geometry/amenities to derive one from)
/// reproduces the pre-#490 behavior exactly: no direction alert, same as
/// before.
///
/// Issue #229: when [daylight] is non-empty, drops any alert whose window
/// is not entirely inside one of its sunrise-sunset pairs — a night-time
/// window (e.g. 00:00-04:00) is never reported, and once today's sunset has
/// passed, only a later day's window (already present in [daylight], which
/// covers several forecast days) can still match. An empty [daylight] (the
/// API returned no sunrise/sunset, see [DaylightWindow]) disables this
/// filter entirely rather than dropping every alert.
///
/// Issue #252: every [ForecastAlert.message] is day-prefixed ("tomorrow",
/// or the weekday name beyond that) whenever its window isn't on [now]'s
/// calendar day — see `_dayPhrase`. Combined with the #229 daylight filter
/// above, this is what stops an evening session (after today's sunset,
/// when only tomorrow's windows are left) from showing a bare hour like
/// "Clouds moving in around 14:00" that reads as already in the past.
List<ForecastAlert> buildForecastAlerts({
  required List<WeatherHourly> weather,
  required List<SeaHourly> sea,
  List<DaylightWindow> daylight = const [],
  double? seawardBearingDegrees,
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();

  final alerts = <ForecastAlert>[
    ..._collectAlerts<WeatherHourly>(
      hourly: weather,
      timeOf: (h) => h.time,
      type: ForecastAlertType.wind,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) =>
          _evaluateWind(twoBack?.windSpeed, prev.windSpeed, curr.windSpeed),
    ),
    ..._collectAlerts<WeatherHourly>(
      hourly: weather,
      timeOf: (h) => h.time,
      type: ForecastAlertType.clouds,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) =>
          _evaluateClouds(prev.weatherCode, curr.weatherCode),
    ),
    ..._collectAlerts<WeatherHourly>(
      hourly: weather,
      timeOf: (h) => h.time,
      type: ForecastAlertType.rain,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) =>
          _evaluateRain(prev.rainChancePercent, curr.rainChancePercent),
    ),
    ..._collectAlerts<SeaHourly>(
      hourly: sea,
      timeOf: (h) => h.time,
      type: ForecastAlertType.waves,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) =>
          _evaluateWaves(prev.waveHeight, curr.waveHeight),
    ),
    ..._collectAlerts<SeaHourly>(
      hourly: sea,
      timeOf: (h) => h.time,
      type: ForecastAlertType.current,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) => _evaluateCurrent(
        twoBack?.currentVelocity,
        prev.currentVelocity,
        curr.currentVelocity,
      ),
    ),
    ..._collectAlerts<SeaHourly>(
      hourly: sea,
      timeOf: (h) => h.time,
      type: ForecastAlertType.current,
      now: effectiveNow,
      evaluate: (twoBack, prev, curr) => _evaluateCurrentDirection(
        prev.currentDirection,
        curr.currentDirection,
        seawardBearingDegrees,
      ),
    ),
  ];

  final filtered = daylight.isEmpty
      ? alerts
      : alerts
            .where((a) => _isInsideAnyDaylightWindow(a.start, a.end, daylight))
            .toList();

  filtered.sort((a, b) => a.start.compareTo(b.start));
  return filtered;
}

/// True when `[start, end]` falls entirely within at least one of
/// [daylight]'s sunrise-sunset pairs (inclusive of both boundaries, so an
/// alert starting exactly at sunrise or ending exactly at sunset still
/// counts).
bool _isInsideAnyDaylightWindow(
  DateTime start,
  DateTime end,
  List<DaylightWindow> daylight,
) {
  for (final window in daylight) {
    if (!start.isBefore(window.sunrise) && !end.isAfter(window.sunset)) {
      return true;
    }
  }
  return false;
}

/// Issue #229: a single heads-up comparing the current hour to the next
/// one, using the exact same rules/thresholds [buildForecastAlerts] uses
/// (no new thresholds). Unlike [buildForecastAlerts] this is never
/// filtered by daylight — it answers "what changes in the next hour from
/// right now", so it stays visible after sunset too. Its message still
/// goes through the same #252 day-prefixing as [buildForecastAlerts]'s, so
/// the rare case of "the current hour" being just before midnight and "the
/// next hour" just after it reads as e.g. "...by tomorrow 00:00", not a
/// bare, same-looking hour.
///
/// Returns null when there is no hourly entry at or before [now] (nothing
/// to compare "the next hour" against yet), when the latest such entry is
/// more than [_maxCurrentHourStaleness] old (stale cached data — e.g. the
/// app was backgrounded for hours — must not be relabelled "Next hour"),
/// when there's no following entry, or when nothing notable changes. When
/// more than one rule fires for the same hour pair, the most severe one
/// wins; a tie keeps evaluation order (wind, clouds, rain, waves, current).
ForecastAlert? buildNextHourNote({
  required List<WeatherHourly> weather,
  required List<SeaHourly> sea,
  double? seawardBearingDegrees,
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final candidates = <ForecastAlert>[];

  void collect<T>({
    required List<T> hourly,
    required DateTime Function(T) timeOf,
    required ForecastAlertType type,
    required _Trigger? Function(T? twoBack, T previous, T current) evaluate,
  }) {
    final currentIndex = _indexOfCurrentHour(hourly, timeOf, effectiveNow);
    if (currentIndex == null || currentIndex + 1 >= hourly.length) return;
    if (effectiveNow.difference(timeOf(hourly[currentIndex])) >=
        _maxCurrentHourStaleness) {
      return;
    }

    final twoBack = currentIndex >= 1 ? hourly[currentIndex - 1] : null;
    final current = hourly[currentIndex];
    final next = hourly[currentIndex + 1];
    final trigger = evaluate(twoBack, current, next);
    if (trigger == null) return;

    final start = timeOf(current);
    final end = timeOf(next);
    candidates.add(
      ForecastAlert(
        type: type,
        start: start,
        end: end,
        severity: trigger.severity,
        message: _messageFor(trigger.reason, start, end, effectiveNow),
      ),
    );
  }

  collect<WeatherHourly>(
    hourly: weather,
    timeOf: (h) => h.time,
    type: ForecastAlertType.wind,
    evaluate: (twoBack, prev, curr) =>
        _evaluateWind(twoBack?.windSpeed, prev.windSpeed, curr.windSpeed),
  );
  collect<WeatherHourly>(
    hourly: weather,
    timeOf: (h) => h.time,
    type: ForecastAlertType.clouds,
    evaluate: (twoBack, prev, curr) =>
        _evaluateClouds(prev.weatherCode, curr.weatherCode),
  );
  collect<WeatherHourly>(
    hourly: weather,
    timeOf: (h) => h.time,
    type: ForecastAlertType.rain,
    evaluate: (twoBack, prev, curr) =>
        _evaluateRain(prev.rainChancePercent, curr.rainChancePercent),
  );
  collect<SeaHourly>(
    hourly: sea,
    timeOf: (h) => h.time,
    type: ForecastAlertType.waves,
    evaluate: (twoBack, prev, curr) =>
        _evaluateWaves(prev.waveHeight, curr.waveHeight),
  );
  collect<SeaHourly>(
    hourly: sea,
    timeOf: (h) => h.time,
    type: ForecastAlertType.current,
    evaluate: (twoBack, prev, curr) => _evaluateCurrent(
      twoBack?.currentVelocity,
      prev.currentVelocity,
      curr.currentVelocity,
    ),
  );
  collect<SeaHourly>(
    hourly: sea,
    timeOf: (h) => h.time,
    type: ForecastAlertType.current,
    evaluate: (twoBack, prev, curr) => _evaluateCurrentDirection(
      prev.currentDirection,
      curr.currentDirection,
      seawardBearingDegrees,
    ),
  );

  if (candidates.isEmpty) return null;

  var best = candidates.first;
  for (final candidate in candidates.skip(1)) {
    if (candidate.severity.index > best.severity.index) best = candidate;
  }
  return best;
}

/// The hourly entry whose [timeOf] is the latest one at or before [now] —
/// "the current hour" — or null when every entry is in the future (nothing
/// to anchor "the next hour" to yet). Mirrors the latest-at-or-before
/// lookup `WeatherCondition.fromJson` uses for Open-Meteo's `current.time`.
int? _indexOfCurrentHour<T>(
  List<T> hourly,
  DateTime Function(T) timeOf,
  DateTime now,
) {
  int? bestIndex;
  for (var i = 0; i < hourly.length; i++) {
    final t = timeOf(hourly[i]);
    if (t.isAfter(now)) continue;
    if (bestIndex == null || t.isAfter(timeOf(hourly[bestIndex]))) {
      bestIndex = i;
    }
  }
  return bestIndex;
}

// --- Rule evaluation --------------------------------------------------------
//
// Why a trigger fired, so the message can be worded precisely. Kept
// separate from [ForecastAlertSeverity] since e.g. both a rise and a
// moderate-threshold crossing are [ForecastAlertSeverity.moderate] but read
// differently.
enum _Reason {
  windRise,
  windCrossModerate,
  windCrossHigh,
  waveRise,
  waveCrossModerate,
  waveCrossHigh,
  cloudsClosingIn,
  rainCrossModerate,
  rainCrossHigh,
  currentRise,
  currentAwayFromShore,
}

typedef _Trigger = ({ForecastAlertSeverity severity, _Reason reason});

/// Wind rule: a rise of >= [windRiseThresholdKmh] within a 2-hour window
/// (checked against the previous hour AND, if available, the hour before
/// that — so a gradual climb like 5 -> 11 -> 17 km/h still fires even though
/// neither single hour-to-hour step reaches the threshold on its own), OR
/// crossing [moderateWindSpeedKmh]/[highWindSpeedKmh] (reused from
/// `swim_suitability.dart`). A `null` reading means "no data to compare",
/// not "0 km/h", so that comparison is skipped.
_Trigger? _evaluateWind(double? twoBack, double? prev, double? curr) {
  if (prev == null || curr == null) return null;

  if (prev < highWindSpeedKmh && curr >= highWindSpeedKmh) {
    return (
      severity: ForecastAlertSeverity.high,
      reason: _Reason.windCrossHigh,
    );
  }
  if (prev < moderateWindSpeedKmh && curr >= moderateWindSpeedKmh) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.windCrossModerate,
    );
  }
  if (curr - prev >= windRiseThresholdKmh) {
    return (severity: ForecastAlertSeverity.moderate, reason: _Reason.windRise);
  }
  if (twoBack != null && curr - twoBack >= windRiseThresholdKmh) {
    return (severity: ForecastAlertSeverity.moderate, reason: _Reason.windRise);
  }
  return null;
}

/// Waves rule: a rise of >= [waveRiseThresholdM] from the previous hour to
/// this one, OR crossing [moderateWaveHeightM]/[highWaveHeightM] (reused
/// from `swim_suitability.dart`). A `null` reading on either side is
/// skipped, never treated as 0m.
_Trigger? _evaluateWaves(double? prev, double? curr) {
  if (prev == null || curr == null) return null;

  if (prev < highWaveHeightM && curr >= highWaveHeightM) {
    return (
      severity: ForecastAlertSeverity.high,
      reason: _Reason.waveCrossHigh,
    );
  }
  if (prev < moderateWaveHeightM && curr >= moderateWaveHeightM) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.waveCrossModerate,
    );
  }
  if (curr - prev >= waveRiseThresholdM) {
    return (severity: ForecastAlertSeverity.moderate, reason: _Reason.waveRise);
  }
  return null;
}

/// Current speed rule: a rise of >= [currentRiseThresholdKmh] within a
/// 2-hour window (same two-hour lookback as [_evaluateWind]). There is no
/// crossing-a-threshold variant — `swim_suitability.dart` has no current
/// speed bands to reuse, unlike wind/waves/rain. This only covers the
/// "its speed rises" half of the owner's current-alert request; see
/// [_evaluateCurrentDirection] for the "turns `awayFromShore`" half. A
/// `null` reading on either side means "no data to compare" — current data
/// is commonly absent close to shore — so it is skipped, never treated as
/// 0 km/h.
_Trigger? _evaluateCurrent(double? twoBack, double? prev, double? curr) {
  if (prev == null || curr == null) return null;

  if (curr - prev >= currentRiseThresholdKmh) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.currentRise,
    );
  }
  if (twoBack != null && curr - twoBack >= currentRiseThresholdKmh) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.currentRise,
    );
  }
  return null;
}

/// Current direction rule (issue #490, finishing #168's other half): a
/// `high`-severity alert exactly when the current's direction of travel
/// transitions from anything else into [ShoreRelation.awayFromShore]
/// between the previous hour and this one — a drift-out/rip-current risk
/// heads-up, the same shore-relative classification `home_screen.dart`'s
/// Sea section already shows for "now". Unlike [_evaluateCurrent] this
/// looks only at the immediate previous hour (no 2-hour lookback): a
/// transition either happens between consecutive hours or it doesn't,
/// there is no equivalent of a "rise spread across two hours" for a
/// discrete classification.
///
/// Staying `awayFromShore` across further hours without a fresh
/// transition does not re-trigger (handled by [_collectAlerts]'s run
/// merging, same as every other rule here). A `null` [seawardBearingDegrees]
/// (no beach geometry/amenities for the selected location) or a `null`
/// current direction on either hour skips the check — never invents a
/// direction or a relation.
_Trigger? _evaluateCurrentDirection(
  double? prevDirection,
  double? currDirection,
  double? seawardBearingDegrees,
) {
  if (seawardBearingDegrees == null) return null;
  if (prevDirection == null || currDirection == null) return null;

  final prevRelation = classifyDirection(
    degrees: prevDirection,
    convention: DirectionConvention.flowingToward,
    seawardBearingDegrees: seawardBearingDegrees,
  );
  final currRelation = classifyDirection(
    degrees: currDirection,
    convention: DirectionConvention.flowingToward,
    seawardBearingDegrees: seawardBearingDegrees,
  );

  if (currRelation == ShoreRelation.awayFromShore &&
      prevRelation != ShoreRelation.awayFromShore) {
    return (
      severity: ForecastAlertSeverity.high,
      reason: _Reason.currentAwayFromShore,
    );
  }
  return null;
}

/// Rain rule: crossing [moderateRainChancePercent]/[highRainChancePercent]
/// (reused from `swim_suitability.dart`). Unlike wind/waves there is no
/// "rise" variant — a climbing-but-still-low rain chance (e.g. 5% -> 15%)
/// isn't actionable the way a sudden gust or swell is. A `null` reading on
/// either side is skipped, never treated as 0%.
_Trigger? _evaluateRain(double? prev, double? curr) {
  if (prev == null || curr == null) return null;

  if (prev < highRainChancePercent && curr >= highRainChancePercent) {
    return (
      severity: ForecastAlertSeverity.high,
      reason: _Reason.rainCrossHigh,
    );
  }
  if (prev < moderateRainChancePercent && curr >= moderateRainChancePercent) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.rainCrossModerate,
    );
  }
  return null;
}

/// The two cloud buckets the [_evaluateClouds] rule cares about. Mirrors
/// `home_screen.dart`'s `_iconForWeatherCode` grouping of Open-Meteo's WMO
/// weather codes (see also `weather_code.dart`'s `weatherCodeDescription`),
/// narrowed down to just "clear-ish" vs. "overcast or worse" since that is
/// the only transition this rule reports on.
enum _CloudBucket { clearOrPartlyCloudy, overcastOrWorse, other }

/// The exact WMO "snow" codes (`weatherCodeDescription`'s Snow/Snow
/// Grains/Snow Showers cases; also `swim_suitability.dart`'s
/// `_snowOrFreezingCodes` minus the freezing-drizzle/rain codes already
/// covered by [_cloudBucket]'s rain range). Deliberately narrower than
/// `home_screen.dart`'s icon grouping (`71..86`), which also sweeps in the
/// two WMO-undefined codes 83/84 as a decorative fallback -- this alert
/// should not fire for a code that isn't a real weather condition.
const _snowCodes = {71, 73, 75, 77, 85, 86};

_CloudBucket _cloudBucket(int weatherCode) {
  if (weatherCode == 0 || weatherCode == 1 || weatherCode == 2) {
    return _CloudBucket.clearOrPartlyCloudy;
  }
  final isOvercast = weatherCode == 3;
  final isRainOrSnow =
      (weatherCode >= 51 && weatherCode <= 67) ||
      (weatherCode >= 80 && weatherCode <= 82) ||
      _snowCodes.contains(weatherCode);
  final isThunderstorm =
      weatherCode == 95 || weatherCode == 96 || weatherCode == 99;
  if (isOvercast || isRainOrSnow || isThunderstorm) {
    return _CloudBucket.overcastOrWorse;
  }
  return _CloudBucket.other;
}

/// Clouds rule: the weather code moves from clear/partly-cloudy into
/// overcast/rain/thunderstorm between the previous hour and this one.
/// `weatherCode` is never null on [WeatherHourly], so there is no null case
/// to skip here.
_Trigger? _evaluateClouds(int prev, int curr) {
  final prevBucket = _cloudBucket(prev);
  final currBucket = _cloudBucket(curr);
  if (prevBucket == _CloudBucket.clearOrPartlyCloudy &&
      currBucket == _CloudBucket.overcastOrWorse) {
    return (
      severity: ForecastAlertSeverity.moderate,
      reason: _Reason.cloudsClosingIn,
    );
  }
  return null;
}

// --- Windowing: merge adjacent triggered hours into one alert --------------

/// Walks [hourly] pairwise (previous hour, current hour), evaluates [evaluate]
/// for each pair whose current hour is after [now], and merges contiguous
/// triggered hours into one [ForecastAlert] per run instead of one per hour.
List<ForecastAlert> _collectAlerts<T>({
  required List<T> hourly,
  required DateTime Function(T) timeOf,
  required ForecastAlertType type,
  required DateTime now,
  required _Trigger? Function(T? twoBack, T previous, T current) evaluate,
}) {
  final triggeredAt = <int, _Trigger>{};
  for (var i = 1; i < hourly.length; i++) {
    if (!timeOf(hourly[i]).isAfter(now)) continue;
    final twoBack = i >= 2 ? hourly[i - 2] : null;
    final trigger = evaluate(twoBack, hourly[i - 1], hourly[i]);
    if (trigger != null) triggeredAt[i] = trigger;
  }

  final alerts = <ForecastAlert>[];
  int? runStart;
  int runEnd = -1;
  for (var i = 1; i < hourly.length; i++) {
    if (triggeredAt.containsKey(i)) {
      runStart ??= i;
      runEnd = i;
      continue;
    }
    if (runStart != null) {
      alerts.add(
        _buildAlert(type, hourly, timeOf, triggeredAt, runStart, runEnd, now),
      );
      runStart = null;
    }
  }
  if (runStart != null) {
    alerts.add(
      _buildAlert(type, hourly, timeOf, triggeredAt, runStart, runEnd, now),
    );
  }
  return alerts;
}

/// Builds the merged [ForecastAlert] for one contiguous run of triggered
/// hour indices `[runStart, runEnd]`. [start] is the reading right before
/// the rule first fired (the pre-trigger baseline); [end] is the last hour
/// the rule was still firing for. When more than one hour in the run has
/// the maximum severity, the latest one's wording is used (it best reflects
/// where the trend currently stands). [now] is only used for [_messageFor]'s
/// #252 day-prefixing.
ForecastAlert _buildAlert<T>(
  ForecastAlertType type,
  List<T> hourly,
  DateTime Function(T) timeOf,
  Map<int, _Trigger> triggeredAt,
  int runStart,
  int runEnd,
  DateTime now,
) {
  final start = timeOf(hourly[runStart - 1]);
  final end = timeOf(hourly[runEnd]);

  var best = triggeredAt[runStart]!;
  for (var i = runStart + 1; i <= runEnd; i++) {
    final candidate = triggeredAt[i]!;
    if (candidate.severity.index >= best.severity.index) best = candidate;
  }

  return ForecastAlert(
    type: type,
    start: start,
    end: end,
    severity: best.severity,
    message: _messageFor(best.reason, start, end, now),
  );
}

/// Issue #252: full weekday names for [_dayPhrase], e.g. a Thursday-evening
/// session looking at Saturday's window. Spelled out in full (unlike
/// `forecast_alert_list.dart`'s `_weekdayAbbreviations`, used for the
/// compact time-window label) since this is embedded in a sentence, where a
/// 3-letter abbreviation reads worse.
const _weekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// The number of calendar days from [b]'s date to [a]'s date (1 when [a] is
/// the day right after [b]). Deliberately computed via [DateTime.utc] on
/// just the year/month/day fields rather than `a.difference(b).inDays` on
/// local midnights: a local-time subtraction crosses a spring-forward
/// daylight-saving transition as a 23-hour gap (`inDays` truncates that to
/// `0`, so "tomorrow" would misfire as today's weekday name) and a
/// fall-back transition as 25 hours (harmless here, but still not the
/// calendar-day count this is meant to express). UTC has no daylight
/// saving, so the same year/month/day pair always differs by an exact
/// 24-hour multiple there.
int _calendarDayDiff(DateTime a, DateTime b) {
  final utcA = DateTime.utc(a.year, a.month, a.day);
  final utcB = DateTime.utc(b.year, b.month, b.day);
  return utcA.difference(utcB).inDays;
}

/// Issue #252: the word(s) to insert before a time so a message never reads
/// as a bare, past-looking hour when [time]'s calendar day differs from
/// [now]'s — the root cause of "Clouds moving in around 14:00" looking wrong
/// in the evening, when the only window left is tomorrow's. Empty (no
/// prefix) when [time] is on [now]'s own day, `'tomorrow '` for the next
/// day, and the full weekday name beyond that (e.g. `'Saturday '`) — always
/// with a trailing space so it can be spliced directly in front of the
/// `HH:mm` label, and empty otherwise so no double space appears for today.
String _dayPhrase(DateTime time, DateTime now) {
  if (_isSameDay(time, now)) return '';
  final dayDiff = _calendarDayDiff(time, now);
  if (dayDiff == 1) return 'tomorrow ';
  // [time] can land on a day before [now]'s for the pre-trigger baseline
  // half of a window (e.g. "start" is 23:00 yesterday when "now" has just
  // ticked past midnight) — "yesterday" reads correctly there, instead of
  // a weekday name that would otherwise sound like a future day.
  if (dayDiff == -1) return 'yesterday ';
  return '${_weekdayNames[time.weekday - 1]} ';
}

/// A "between $start and $end" clause with a day phrase (see [_dayPhrase])
/// spliced in. When [start] and [end] land on the same day relative to
/// [now] (by far the common case — these are hourly windows), the phrase is
/// said once, before "between", e.g. "tomorrow between 09:00 and 10:00".
/// When they don't (a window straddling midnight with no daylight filter in
/// effect), each side gets its own phrase instead, e.g. "between 23:00 and
/// tomorrow 00:00", so neither hour is left to be misread as today's.
String _betweenPhrase(DateTime start, DateTime end, DateTime now) {
  final startPhrase = _dayPhrase(start, now);
  final endPhrase = _dayPhrase(end, now);
  final startLabel = _formatHour(start);
  final endLabel = _formatHour(end);
  if (startPhrase == endPhrase) {
    return '${startPhrase}between $startLabel and $endLabel';
  }
  return 'between $startPhrase$startLabel and $endPhrase$endLabel';
}

String _messageFor(_Reason reason, DateTime start, DateTime end, DateTime now) {
  final startLabel = _formatHour(start);
  final endLabel = _formatHour(end);
  final between = _betweenPhrase(start, end, now);
  switch (reason) {
    case _Reason.windRise:
      return 'Wind picks up $between.';
    case _Reason.windCrossModerate:
      return 'Wind crosses ${moderateWindSpeedKmh.round()} km/h $between — '
          'getting breezy.';
    case _Reason.windCrossHigh:
      return 'Wind crosses ${highWindSpeedKmh.round()} km/h $between — '
          'strong wind expected.';
    case _Reason.waveRise:
      return 'Waves may rise $between.';
    case _Reason.waveCrossModerate:
      return 'Waves cross ${moderateWaveHeightM}m $between — getting choppy.';
    case _Reason.waveCrossHigh:
      return 'Waves cross ${highWaveHeightM}m $between — rough seas '
          'expected.';
    case _Reason.cloudsClosingIn:
      final startPhrase = _dayPhrase(start, now);
      final endPhrase = _dayPhrase(end, now);
      final closeInDay = startPhrase == endPhrase ? '' : endPhrase;
      return 'Clouds moving in ${startPhrase}around $startLabel, sky will '
          'close in by $closeInDay$endLabel.';
    case _Reason.rainCrossModerate:
      return 'Rain chance crosses $moderateRainChancePercent% $between.';
    case _Reason.rainCrossHigh:
      return 'Rain chance crosses $highRainChancePercent% $between — bring '
          'a cover.';
    case _Reason.currentRise:
      return 'Current picks up $between.';
    case _Reason.currentAwayFromShore:
      return 'Current turns away from shore $between — drift-out risk, '
          'stay close!';
  }
}

String _formatHour(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
