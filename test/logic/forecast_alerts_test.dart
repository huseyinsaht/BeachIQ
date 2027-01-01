import 'package:beachiq/logic/forecast_alerts.dart';
import 'package:beachiq/logic/swim_suitability.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/builders.dart';

void main() {
  // A fixed "now" well before every hourly reading used below, so every
  // reading in these tests counts as a future hour unless a test says
  // otherwise.
  final now = DateTime(2024, 1, 1, 8, 30);
  DateTime h(int hour) => DateTime(2024, 1, 1, hour);

  group('buildForecastAlerts', () {
    group('wind rule', () {
      test(
        'given wind rising >= ${windRiseThresholdKmh}km/h within an hour '
        'without crossing a threshold, buildForecastAlerts -> one wind alert',
        () {
          final weather = [
            aWeatherHourly(time: h(9), windSpeed: 5),
            aWeatherHourly(time: h(10), windSpeed: 16), // +11, still < 20
          ];

          final alerts = buildForecastAlerts(
            weather: weather,
            sea: const [],
            now: now,
          );

          expect(alerts, hasLength(1));
          expect(alerts.single.type, ForecastAlertType.wind);
          expect(alerts.single.severity, ForecastAlertSeverity.moderate);
          expect(alerts.single.start, h(9));
          expect(alerts.single.end, h(10));
          expect(alerts.single.message, contains('09:00'));
          expect(alerts.single.message, contains('10:00'));
        },
      );

      test('given wind crossing the moderate or high threshold, '
          'buildForecastAlerts -> a wind alert with matching severity', () {
        final moderateCrossing = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: moderateWindSpeedKmh - 5),
            aWeatherHourly(time: h(10), windSpeed: moderateWindSpeedKmh + 1),
          ],
          sea: const [],
          now: now,
        );
        expect(moderateCrossing, hasLength(1));
        expect(
          moderateCrossing.single.severity,
          ForecastAlertSeverity.moderate,
        );
        expect(
          moderateCrossing.single.message,
          contains('${moderateWindSpeedKmh.round()}'),
        );

        final highCrossing = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: highWindSpeedKmh - 5),
            aWeatherHourly(time: h(10), windSpeed: highWindSpeedKmh + 1),
          ],
          sea: const [],
          now: now,
        );
        expect(highCrossing, hasLength(1));
        expect(highCrossing.single.severity, ForecastAlertSeverity.high);
        expect(
          highCrossing.single.message,
          contains('${highWindSpeedKmh.round()}'),
        );
      });

      test('given wind reaching exactly the moderate or high threshold, '
          'buildForecastAlerts -> a wind alert fires at the threshold value '
          'itself', () {
        final atModerateBoundary = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: moderateWindSpeedKmh - 1),
            aWeatherHourly(time: h(10), windSpeed: moderateWindSpeedKmh),
          ],
          sea: const [],
          now: now,
        );
        expect(atModerateBoundary, hasLength(1));
        expect(
          atModerateBoundary.single.severity,
          ForecastAlertSeverity.moderate,
        );

        final atHighBoundary = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: highWindSpeedKmh - 1),
            aWeatherHourly(time: h(10), windSpeed: highWindSpeedKmh),
          ],
          sea: const [],
          now: now,
        );
        expect(atHighBoundary, hasLength(1));
        expect(atHighBoundary.single.severity, ForecastAlertSeverity.high);
      });

      test('given wind already at or above the moderate or high threshold '
          'the previous hour, buildForecastAlerts -> no wind alert for '
          'staying there', () {
        final alreadyAtModerate = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: moderateWindSpeedKmh),
            aWeatherHourly(time: h(10), windSpeed: moderateWindSpeedKmh + 3),
          ],
          sea: const [],
          now: now,
        );
        expect(alreadyAtModerate, isEmpty);

        final alreadyAtHigh = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: highWindSpeedKmh),
            aWeatherHourly(time: h(10), windSpeed: highWindSpeedKmh + 3),
          ],
          sea: const [],
          now: now,
        );
        expect(alreadyAtHigh, isEmpty);
      });

      test('given wind that neither rises enough nor crosses a threshold, '
          'buildForecastAlerts -> no wind alert', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 10),
            aWeatherHourly(time: h(10), windSpeed: 15),
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given wind rising by exactly ${windRiseThresholdKmh}km/h within '
          'an hour, buildForecastAlerts -> a wind alert fires at the rise '
          'threshold itself', () {
        final atBoundary = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5),
            // exactly +windRiseThresholdKmh
            aWeatherHourly(time: h(10), windSpeed: 5 + windRiseThresholdKmh),
          ],
          sea: const [],
          now: now,
        );
        expect(atBoundary, hasLength(1));
        expect(atBoundary.single.type, ForecastAlertType.wind);
        expect(atBoundary.single.severity, ForecastAlertSeverity.moderate);

        final justUnder = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5),
            // just under windRiseThresholdKmh
            aWeatherHourly(
              time: h(10),
              windSpeed: 5 + windRiseThresholdKmh - 0.1,
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(justUnder, isEmpty);
      });

      test('given wind rising >= ${windRiseThresholdKmh}km/h gradually over 2 '
          'hours with no single hour-to-hour step reaching the threshold, '
          'buildForecastAlerts -> one wind alert', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5),
            aWeatherHourly(time: h(10), windSpeed: 11), // +6, under alone
            aWeatherHourly(time: h(11), windSpeed: 17), // +6, under alone
            // but hour 11 vs hour 9 (two back) is +12, over the threshold
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.wind);
        expect(alerts.single.severity, ForecastAlertSeverity.moderate);
        expect(alerts.single.end, h(11));
      });
    });

    group('waves rule', () {
      test(
        'given waves rising >= ${waveRiseThresholdM}m within an hour without '
        'crossing a threshold, buildForecastAlerts -> one waves alert',
        () {
          final sea = [
            aSeaHourly(time: h(9), waveHeight: 0.2),
            aSeaHourly(time: h(10), waveHeight: 0.5), // +0.3, still < 0.6
          ];

          final alerts = buildForecastAlerts(
            weather: const [],
            sea: sea,
            now: now,
          );

          expect(alerts, hasLength(1));
          expect(alerts.single.type, ForecastAlertType.waves);
          expect(alerts.single.severity, ForecastAlertSeverity.moderate);
          expect(alerts.single.start, h(9));
          expect(alerts.single.end, h(10));
        },
      );

      test('given waves rising just under ${waveRiseThresholdM}m within an '
          'hour without crossing a threshold, buildForecastAlerts -> no '
          'waves alert', () {
        final sea = [
          aSeaHourly(time: h(9), waveHeight: 0.2),
          // +0.29, just under waveRiseThresholdM, still < 0.6
          aSeaHourly(time: h(10), waveHeight: 0.2 + waveRiseThresholdM - 0.01),
        ];

        final alerts = buildForecastAlerts(
          weather: const [],
          sea: sea,
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given waves crossing the moderate or high threshold, '
          'buildForecastAlerts -> a waves alert with matching severity', () {
        final moderateCrossing = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: moderateWaveHeightM - 0.1),
            aSeaHourly(time: h(10), waveHeight: moderateWaveHeightM + 0.05),
          ],
          now: now,
        );
        expect(moderateCrossing, hasLength(1));
        expect(
          moderateCrossing.single.severity,
          ForecastAlertSeverity.moderate,
        );

        final highCrossing = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: highWaveHeightM - 0.1),
            aSeaHourly(time: h(10), waveHeight: highWaveHeightM + 0.05),
          ],
          now: now,
        );
        expect(highCrossing, hasLength(1));
        expect(highCrossing.single.severity, ForecastAlertSeverity.high);
      });

      test('given waves reaching exactly the moderate or high threshold, '
          'buildForecastAlerts -> a waves alert fires at the threshold '
          'value itself', () {
        final atModerateBoundary = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: moderateWaveHeightM - 0.1),
            aSeaHourly(time: h(10), waveHeight: moderateWaveHeightM),
          ],
          now: now,
        );
        expect(atModerateBoundary, hasLength(1));
        expect(
          atModerateBoundary.single.severity,
          ForecastAlertSeverity.moderate,
        );

        final atHighBoundary = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: highWaveHeightM - 0.1),
            aSeaHourly(time: h(10), waveHeight: highWaveHeightM),
          ],
          now: now,
        );
        expect(atHighBoundary, hasLength(1));
        expect(atHighBoundary.single.severity, ForecastAlertSeverity.high);
      });

      test('given waves already at or above the moderate or high threshold '
          'the previous hour, buildForecastAlerts -> no waves alert for '
          'staying there', () {
        final alreadyAtModerate = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: moderateWaveHeightM),
            aSeaHourly(time: h(10), waveHeight: moderateWaveHeightM + 0.2),
          ],
          now: now,
        );
        expect(alreadyAtModerate, isEmpty);

        final alreadyAtHigh = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: highWaveHeightM),
            aSeaHourly(time: h(10), waveHeight: highWaveHeightM + 0.2),
          ],
          now: now,
        );
        expect(alreadyAtHigh, isEmpty);
      });
    });

    group('current rule', () {
      test('given current speed rising >= ${currentRiseThresholdKmh}km/h '
          'within an hour, buildForecastAlerts -> one current alert', () {
        final sea = [
          aSeaHourly(time: h(9), currentVelocity: 1.0),
          aSeaHourly(time: h(10), currentVelocity: 3.5), // +2.5
        ];

        final alerts = buildForecastAlerts(
          weather: const [],
          sea: sea,
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.current);
        expect(alerts.single.severity, ForecastAlertSeverity.moderate);
        expect(alerts.single.start, h(9));
        expect(alerts.single.end, h(10));
      });

      test('given current speed rising gradually over 2 hours with no single '
          'hour-to-hour step reaching the threshold, buildForecastAlerts -> '
          'one current alert', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentVelocity: 1.0),
            aSeaHourly(time: h(10), currentVelocity: 2.2), // +1.2, under
            aSeaHourly(time: h(11), currentVelocity: 3.4), // +1.2, under
            // but hour 11 vs hour 9 (two back) is +2.4, over threshold
          ],
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.current);
      });

      test('given current speed that does not rise enough, '
          'buildForecastAlerts -> no current alert', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentVelocity: 1.0),
            aSeaHourly(time: h(10), currentVelocity: 1.5),
          ],
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given current speed rising by exactly '
          '${currentRiseThresholdKmh}km/h within an hour, '
          'buildForecastAlerts -> a current alert fires at the rise '
          'threshold itself', () {
        final atBoundary = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentVelocity: 1.0),
            // exactly +currentRiseThresholdKmh
            aSeaHourly(
              time: h(10),
              currentVelocity: 1.0 + currentRiseThresholdKmh,
            ),
          ],
          now: now,
        );
        expect(atBoundary, hasLength(1));
        expect(atBoundary.single.type, ForecastAlertType.current);

        final justUnder = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentVelocity: 1.0),
            // just under currentRiseThresholdKmh
            aSeaHourly(
              time: h(10),
              currentVelocity: 1.0 + currentRiseThresholdKmh - 0.1,
            ),
          ],
          now: now,
        );
        expect(justUnder, isEmpty);
      });

      test('given a null current reading, buildForecastAlerts -> that hour '
          'is skipped, never treated as 0 km/h', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9)), // currentVelocity null
            aSeaHourly(time: h(10), currentVelocity: 5.0),
          ],
          now: now,
        );

        expect(alerts, isEmpty);
      });
    });

    group('current direction rule (issue #490)', () {
      // Seaward bearing of 90° (due east): awayFromShore is ~45-135°,
      // towardShore is ~225-315°, alongShore is everything else.
      const seaward = 90.0;

      test('given the current direction transitions into awayFromShore, '
          'buildForecastAlerts -> one high alert window (merged across '
          'consecutive still-away hours, not one per hour)', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 0), // alongShore
            aSeaHourly(time: h(10), currentDirection: 90), // -> awayFromShore
            aSeaHourly(time: h(11), currentDirection: 90), // still away
            aSeaHourly(time: h(12), currentDirection: 90), // still away
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.current);
        expect(alerts.single.severity, ForecastAlertSeverity.high);
        expect(alerts.single.start, h(9));
        expect(alerts.single.end, h(10));
      });

      test('given the current direction stays awayFromShore throughout with '
          'no fresh transition, buildForecastAlerts -> no alert', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 90),
            aSeaHourly(time: h(10), currentDirection: 90),
            aSeaHourly(time: h(11), currentDirection: 90),
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given a transition into towardShore, buildForecastAlerts -> no '
          'current-direction alert', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 90), // awayFromShore
            aSeaHourly(time: h(10), currentDirection: 270), // towardShore
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given a transition into alongShore, buildForecastAlerts -> no '
          'current-direction alert', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 270), // towardShore
            aSeaHourly(time: h(10), currentDirection: 0), // alongShore
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given the current direction crosses exactly at the '
          'shoreRelationThresholdDegrees boundary (45° off the seaward '
          'bearing), buildForecastAlerts -> the boundary value itself counts '
          'as awayFromShore, just past it does not', () {
        // 46° off seaward (90+... see below) is alongShore; 45° off is
        // the awayFromShore/alongShore cutoff itself (classifyDirection's
        // `<=` comparison), same boundary convention as every other rule
        // in this file (e.g. the wind/wave "at threshold" tests above).
        final atBoundary = buildForecastAlerts(
          weather: const [],
          sea: [
            // 46° off seaward(90) -> alongShore.
            aSeaHourly(time: h(9), currentDirection: 136),
            // exactly 45° off seaward(90) -> awayFromShore (inclusive).
            aSeaHourly(time: h(10), currentDirection: 135),
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );
        expect(atBoundary, hasLength(1));
        expect(atBoundary.single.type, ForecastAlertType.current);
        expect(atBoundary.single.severity, ForecastAlertSeverity.high);

        final justPastBoundary = buildForecastAlerts(
          weather: const [],
          sea: [
            // exactly 45° off seaward(90) -> awayFromShore (inclusive).
            aSeaHourly(time: h(9), currentDirection: 135),
            // 46° off seaward(90) -> alongShore, leaving awayFromShore.
            aSeaHourly(time: h(10), currentDirection: 136),
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );
        expect(justPastBoundary, isEmpty);
      });

      test('given seawardBearingDegrees is null, buildForecastAlerts -> no '
          'away-from-shore alert and the speed-rise rule is unaffected', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 0, currentVelocity: 1.0),
            aSeaHourly(
              time: h(10),
              currentDirection: 90, // would be awayFromShore if not null
              currentVelocity: 3.5, // +2.5, still triggers the rise rule
            ),
          ],
          now: now, // seawardBearingDegrees omitted -> null
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.current);
        expect(alerts.single.severity, ForecastAlertSeverity.moderate);
      });

      test(
        'given a null current direction on either side, '
        'buildForecastAlerts -> that hour is skipped, never treated as 0°',
        () {
          final prevNull = buildForecastAlerts(
            weather: const [],
            sea: [
              aSeaHourly(time: h(9)), // currentDirection null
              aSeaHourly(time: h(10), currentDirection: 90),
            ],
            seawardBearingDegrees: seaward,
            now: now,
          );
          expect(prevNull, isEmpty);

          final currNull = buildForecastAlerts(
            weather: const [],
            sea: [
              aSeaHourly(time: h(9), currentDirection: 0),
              aSeaHourly(time: h(10)), // currentDirection null
            ],
            seawardBearingDegrees: seaward,
            now: now,
          );
          expect(currNull, isEmpty);
        },
      );

      test('given both a direction transition into awayFromShore and a '
          'speed rise in the same hour window, buildForecastAlerts -> two '
          'distinct alerts', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), currentDirection: 0, currentVelocity: 1.0),
            aSeaHourly(
              time: h(10),
              currentDirection: 90, // -> awayFromShore
              currentVelocity: 3.5, // +2.5, also crosses the rise threshold
            ),
          ],
          seawardBearingDegrees: seaward,
          now: now,
        );

        expect(alerts, hasLength(2));
        expect(
          alerts.map((a) => a.severity),
          containsAll([
            ForecastAlertSeverity.moderate,
            ForecastAlertSeverity.high,
          ]),
        );
        expect(
          alerts.every((a) => a.type == ForecastAlertType.current),
          isTrue,
        );
      });
    });

    group('clouds rule', () {
      test(
        'given the weather code moving from clear/partly-cloudy into '
        'overcast/rain/thunderstorm, buildForecastAlerts -> one clouds alert',
        () {
          final alerts = buildForecastAlerts(
            weather: [
              aWeatherHourly(time: h(13), weatherCode: 1), // mainly clear
              aWeatherHourly(time: h(14), weatherCode: 61), // rain
            ],
            sea: const [],
            now: now,
          );

          expect(alerts, hasLength(1));
          expect(alerts.single.type, ForecastAlertType.clouds);
          expect(alerts.single.start, h(13));
          expect(alerts.single.end, h(14));
          expect(alerts.single.message, contains('14:00'));
        },
      );

      test('given the weather code moving from clear into showers (80-82), '
          'buildForecastAlerts -> one clouds alert', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 1), // mainly clear
            aWeatherHourly(time: h(14), weatherCode: 80), // showers
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.clouds);
      });

      test('given the weather code stays clear, buildForecastAlerts -> no '
          'clouds alert', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 0),
            aWeatherHourly(time: h(14), weatherCode: 2),
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given the weather code moving from clear to exactly the rain '
          "range's bounds (51 or 67), buildForecastAlerts -> one clouds "
          'alert each time', () {
        final atLowerBound = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 1),
            aWeatherHourly(time: h(14), weatherCode: 51), // light rain
          ],
          sea: const [],
          now: now,
        );
        expect(atLowerBound, hasLength(1));
        expect(atLowerBound.single.type, ForecastAlertType.clouds);

        final atUpperBound = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 1),
            aWeatherHourly(time: h(14), weatherCode: 67), // heavy freezing rain
          ],
          sea: const [],
          now: now,
        );
        expect(atUpperBound, hasLength(1));
        expect(atUpperBound.single.type, ForecastAlertType.clouds);
      });

      test('given the weather code moving from clear to just outside the '
          'rain range (50 or 68), buildForecastAlerts -> no clouds alert', () {
        final justBelow = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 1),
            aWeatherHourly(time: h(14), weatherCode: 50), // light drizzle
          ],
          sea: const [],
          now: now,
        );
        expect(justBelow, isEmpty);

        final justAbove = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(13), weatherCode: 1),
            aWeatherHourly(time: h(14), weatherCode: 68), // not WMO-defined
          ],
          sea: const [],
          now: now,
        );
        expect(justAbove, isEmpty);
      });

      test(
        'given the weather code moving from clear to exactly the showers '
        "range's upper bound (82), buildForecastAlerts -> one clouds alert",
        () {
          final alerts = buildForecastAlerts(
            weather: [
              aWeatherHourly(time: h(13), weatherCode: 1),
              aWeatherHourly(time: h(14), weatherCode: 82), // violent showers
            ],
            sea: const [],
            now: now,
          );

          expect(alerts, hasLength(1));
          expect(alerts.single.type, ForecastAlertType.clouds);
        },
      );

      test(
        'given the weather code moving from clear to just outside the '
        'showers range (79 or 83), buildForecastAlerts -> no clouds alert',
        () {
          final justBelow = buildForecastAlerts(
            weather: [
              aWeatherHourly(time: h(13), weatherCode: 1),
              aWeatherHourly(time: h(14), weatherCode: 79), // not WMO-defined
            ],
            sea: const [],
            now: now,
          );
          expect(justBelow, isEmpty);

          final justAbove = buildForecastAlerts(
            weather: [
              aWeatherHourly(time: h(13), weatherCode: 1),
              aWeatherHourly(time: h(14), weatherCode: 83), // not WMO-defined
            ],
            sea: const [],
            now: now,
          );
          expect(justAbove, isEmpty);
        },
      );

      test(
        'given the weather code moving from clear into snow (71, 73, 75, '
        '77, 85 or 86), buildForecastAlerts -> one clouds alert each time',
        () {
          for (final snowCode in [71, 73, 75, 77, 85, 86]) {
            final alerts = buildForecastAlerts(
              weather: [
                aWeatherHourly(time: h(13), weatherCode: 1), // mainly clear
                aWeatherHourly(time: h(14), weatherCode: snowCode),
              ],
              sea: const [],
              now: now,
            );

            expect(
              alerts,
              hasLength(1),
              reason: 'weather code $snowCode should trigger a clouds alert',
            );
            expect(alerts.single.type, ForecastAlertType.clouds);
          }
        },
      );

      test('given the weather code moving from clear to the WMO-undefined '
          'gap codes inside the snow range (74, 76, 83 or 84), '
          'buildForecastAlerts -> no clouds alert', () {
        for (final gapCode in [74, 76, 83, 84]) {
          final alerts = buildForecastAlerts(
            weather: [
              aWeatherHourly(time: h(13), weatherCode: 1),
              aWeatherHourly(time: h(14), weatherCode: gapCode),
            ],
            sea: const [],
            now: now,
          );

          expect(
            alerts,
            isEmpty,
            reason: 'weather code $gapCode is not a real WMO code',
          );
        }
      });
    });

    group('rain rule', () {
      test('given rain chance crossing the moderate or high threshold, '
          'buildForecastAlerts -> a rain alert with matching severity', () {
        final moderateCrossing = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: moderateRainChancePercent - 5,
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: moderateRainChancePercent + 5,
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(moderateCrossing, hasLength(1));
        expect(moderateCrossing.single.type, ForecastAlertType.rain);
        expect(
          moderateCrossing.single.severity,
          ForecastAlertSeverity.moderate,
        );
        expect(
          moderateCrossing.single.message,
          contains('$moderateRainChancePercent'),
        );

        final highCrossing = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: highRainChancePercent - 5,
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: highRainChancePercent + 5,
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(highCrossing, hasLength(1));
        expect(highCrossing.single.severity, ForecastAlertSeverity.high);
        expect(highCrossing.single.message, contains('$highRainChancePercent'));
      });

      test('given rain chance reaching exactly the moderate or high '
          'threshold, buildForecastAlerts -> a rain alert fires at the '
          'threshold value itself', () {
        final atModerateBoundary = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: moderateRainChancePercent - 5,
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: moderateRainChancePercent.toDouble(),
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(atModerateBoundary, hasLength(1));
        expect(
          atModerateBoundary.single.severity,
          ForecastAlertSeverity.moderate,
        );

        final atHighBoundary = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: highRainChancePercent - 5,
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: highRainChancePercent.toDouble(),
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(atHighBoundary, hasLength(1));
        expect(atHighBoundary.single.severity, ForecastAlertSeverity.high);
      });

      test('given rain chance already at or above the moderate or high '
          'threshold the previous hour, buildForecastAlerts -> no rain '
          'alert for staying there', () {
        final alreadyAtModerate = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: moderateRainChancePercent.toDouble(),
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: moderateRainChancePercent + 5,
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(alreadyAtModerate, isEmpty);

        final alreadyAtHigh = buildForecastAlerts(
          weather: [
            aWeatherHourly(
              time: h(9),
              rainChancePercent: highRainChancePercent.toDouble(),
            ),
            aWeatherHourly(
              time: h(10),
              rainChancePercent: highRainChancePercent + 5,
            ),
          ],
          sea: const [],
          now: now,
        );
        expect(alreadyAtHigh, isEmpty);
      });
    });

    group('window merging', () {
      test('given two contiguous triggering hours of the same type, '
          'buildForecastAlerts -> one merged alert, not two', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5),
            aWeatherHourly(time: h(10), windSpeed: 16), // rise, triggers
            aWeatherHourly(time: h(11), windSpeed: 27), // crosses 20, triggers
            // +0 vs hour 11 and +9 vs hour 10 (two back): neither reaches
            // the rise threshold, so this hour does not extend the window.
            aWeatherHourly(time: h(12), windSpeed: 25),
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.type, ForecastAlertType.wind);
        expect(alerts.single.start, h(9));
        expect(alerts.single.end, h(11));
      });
    });

    group('past-hour filtering', () {
      test('given a qualifying transition entirely before now, '
          'buildForecastAlerts -> no alert for it', () {
        final pastNow = DateTime(2024, 1, 1, 12);
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5),
            aWeatherHourly(time: h(10), windSpeed: 30), // would cross+rise
          ],
          sea: const [],
          now: pastNow,
        );

        expect(alerts, isEmpty);
      });

      test('given one hour before now and one after, buildForecastAlerts -> '
          'only the future hour can start/extend a window', () {
        final midNow = DateTime(2024, 1, 1, 9, 30);
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: 5), // before midNow
            aWeatherHourly(time: h(10), windSpeed: 30), // after midNow
          ],
          sea: const [],
          now: midNow,
        );

        expect(alerts, hasLength(1));
        expect(alerts.single.start, h(9));
        expect(alerts.single.end, h(10));
      });
    });

    group('null handling', () {
      test('given a null wind reading, buildForecastAlerts -> that hour is '
          'skipped, never treated as 0 km/h', () {
        // If null were treated as 0, this would read as a rise of 30
        // km/h and a crossing of both thresholds.
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), windSpeed: null),
            aWeatherHourly(time: h(10), windSpeed: 30),
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given a null wave reading, buildForecastAlerts -> that hour is '
          'skipped, never treated as 0m', () {
        final alerts = buildForecastAlerts(
          weather: const [],
          sea: [
            aSeaHourly(time: h(9), waveHeight: 1.0),
            aSeaHourly(time: h(10), waveHeight: null),
          ],
          now: now,
        );

        expect(alerts, isEmpty);
      });

      test('given a null rain chance reading, buildForecastAlerts -> that hour '
          'is skipped, never treated as 0%', () {
        final alerts = buildForecastAlerts(
          weather: [
            aWeatherHourly(time: h(9), rainChancePercent: null),
            aWeatherHourly(time: h(10), rainChancePercent: 80),
          ],
          sea: const [],
          now: now,
        );

        expect(alerts, isEmpty);
      });
    });

    test('given no hourly data at all, buildForecastAlerts -> no alerts', () {
      final alerts = buildForecastAlerts(
        weather: const [],
        sea: const [],
        now: now,
      );

      expect(alerts, isEmpty);
    });

    test('given no explicit now, buildForecastAlerts -> defaults to the '
        'real current time, ignoring a crossing already in the past and '
        'reporting only the one still ahead', () {
      final realNow = DateTime.now();
      final alerts = buildForecastAlerts(
        weather: [
          // A moderate-threshold crossing entirely in the past: must be
          // ignored. A wrong-but-early default (e.g. epoch) would instead
          // treat every one of these hours as "after now" and report it
          // too, so this is what makes the test fail on a bad default
          // rather than just a too-late one.
          aWeatherHourly(
            time: realNow.subtract(const Duration(hours: 2)),
            windSpeed: 5,
          ),
          aWeatherHourly(
            time: realNow.subtract(const Duration(hours: 1)),
            windSpeed: 30,
          ),
          // The only crossing that should be reported.
          aWeatherHourly(
            time: realNow.add(const Duration(hours: 1)),
            windSpeed: 5,
          ),
          aWeatherHourly(
            time: realNow.add(const Duration(hours: 2)),
            windSpeed: 30,
          ),
        ],
        sea: const [],
      );

      expect(alerts, hasLength(1));
      expect(alerts.single.start, realNow.add(const Duration(hours: 1)));
      expect(alerts.single.end, realNow.add(const Duration(hours: 2)));
      expect(alerts.single.type, ForecastAlertType.wind);
    });
  });

  group('buildForecastAlerts daylight filter (issue #229)', () {
    test('given an alert window entirely outside every daylight window, '
        'buildForecastAlerts -> drops it', () {
      final alerts = buildForecastAlerts(
        weather: [
          // A night-time wind crossing: 23:00 -> 00:00, well outside the
          // day's 06:00-20:00 daylight window below.
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 10),
          aWeatherHourly(time: DateTime(2024, 1, 2, 0), windSpeed: 45),
        ],
        sea: const [],
        daylight: [
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 1, 6),
            sunset: DateTime(2024, 1, 1, 20),
          ),
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 2, 6),
            sunset: DateTime(2024, 1, 2, 20),
          ),
        ],
        now: now,
      );

      expect(alerts, isEmpty);
    });

    test('given an alert window entirely inside a daylight window, '
        'buildForecastAlerts -> keeps it', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: h(9), windSpeed: 10),
          aWeatherHourly(time: h(10), windSpeed: 45),
        ],
        sea: const [],
        daylight: [
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 1, 6),
            sunset: DateTime(2024, 1, 1, 20),
          ),
        ],
        now: now,
      );

      expect(alerts, hasLength(1));
    });

    test('given an alert window exactly at the sunrise/sunset boundary, '
        'buildForecastAlerts -> keeps it (inclusive bounds)', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 6), windSpeed: 10),
          aWeatherHourly(time: DateTime(2024, 1, 1, 7), windSpeed: 45),
        ],
        sea: const [],
        daylight: [
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 1, 6),
            sunset: DateTime(2024, 1, 1, 20),
          ),
        ],
        now: DateTime(2024, 1, 1, 5, 30),
      );

      expect(alerts, hasLength(1));
    });

    test('given today\'s sunset has already passed, buildForecastAlerts -> '
        'still matches an alert inside the next day\'s daylight window', () {
      final alerts = buildForecastAlerts(
        weather: [
          // 05:00 -> 06:00 the next day, inside day 2's 06:00-20:00
          // window below (day 1's window ended at 20:00 the day before).
          aWeatherHourly(time: DateTime(2024, 1, 2, 6), windSpeed: 10),
          aWeatherHourly(time: DateTime(2024, 1, 2, 7), windSpeed: 45),
        ],
        sea: const [],
        daylight: [
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 1, 6),
            sunset: DateTime(2024, 1, 1, 20),
          ),
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 2, 6),
            sunset: DateTime(2024, 1, 2, 20),
          ),
        ],
        // Already past day 1's sunset.
        now: DateTime(2024, 1, 1, 21),
      );

      expect(alerts, hasLength(1));
    });

    test('given an empty daylight list (API returned no sunrise/sunset), '
        'buildForecastAlerts -> falls back to unfiltered behaviour', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 10),
          aWeatherHourly(time: DateTime(2024, 1, 2, 0), windSpeed: 45),
        ],
        sea: const [],
        now: now,
      );

      expect(alerts, hasLength(1));
    });
  });

  group('buildForecastAlerts day-prefixed messages (issue #252)', () {
    test('given now is 20:00 and the only transition left is tomorrow\'s, '
        'buildForecastAlerts -> the message says "tomorrow" instead of a '
        'bare, past-looking hour', () {
      // Reproduces the issue as reported: an evening `now`, with an hourly
      // clear-to-overcast transition at 14:00 the next day — after today's
      // sunset, that next-day window is the only one left (see the #229
      // daylight filter), and the message must say "tomorrow" rather than
      // a bare "around 14:00" that reads as already in the past.
      final evening = DateTime(2024, 1, 1, 20);
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(
            time: DateTime(2024, 1, 2, 14),
            weatherCode: 1, // mainly clear
          ),
          aWeatherHourly(
            time: DateTime(2024, 1, 2, 15),
            weatherCode: 61, // rain -> overcast-or-worse
          ),
        ],
        sea: const [],
        daylight: [
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 1, 6),
            sunset: DateTime(2024, 1, 1, 20, 30),
          ),
          aDaylightWindow(
            sunrise: DateTime(2024, 1, 2, 6),
            sunset: DateTime(2024, 1, 2, 20, 30),
          ),
        ],
        now: evening,
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Clouds moving in tomorrow around 14:00, sky will close in by '
        '15:00.',
      );
      expect(alerts.single.message, contains('tomorrow around 14:00'));
      // Never a bare "around 14:00" with no day wording.
      expect(alerts.single.message, isNot(contains('in around 14:00')));
    });

    test('given the alert\'s window is today, buildForecastAlerts -> no day '
        'prefix is added (unchanged bare-hour wording)', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: h(13), weatherCode: 1),
          aWeatherHourly(time: h(14), weatherCode: 61),
        ],
        sea: const [],
        now: now,
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Clouds moving in around 13:00, sky will close in by 14:00.',
      );
    });

    test('given the window is two or more days out, buildForecastAlerts -> '
        'the message is prefixed with the weekday name instead of '
        '"tomorrow"', () {
      // `now` is Monday 2024-01-01; the window below is Wednesday
      // 2024-01-03, i.e. the day after tomorrow.
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 3, 9), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 3, 10), windSpeed: 45),
        ],
        sea: const [],
        now: now,
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Wind crosses ${highWindSpeedKmh.round()} km/h Wednesday between '
        '09:00 and 10:00 — strong wind expected.',
      );
    });

    test('given a window that straddles midnight into tomorrow, '
        'buildForecastAlerts -> each side of "between" gets its own day '
        'word so neither hour reads as today\'s', () {
      // No daylight filtering here (empty `daylight`), so a window
      // spanning 23:00 -> 00:00 can still occur.
      final straddling = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 2, 0), windSpeed: 16),
        ],
        sea: const [],
        now: now,
      );

      expect(straddling, hasLength(1));
      expect(
        straddling.single.message,
        'Wind picks up between 23:00 and tomorrow 00:00.',
      );
    });

    test('given a window entirely on tomorrow (both hours the same day), '
        'buildForecastAlerts -> the day word is said once, not twice', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 2, 9), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 2, 10), windSpeed: 16),
        ],
        sea: const [],
        now: now,
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Wind picks up tomorrow between 09:00 and 10:00.',
      );
    });

    test('given every other alert type (waves, rain, current), '
        'buildForecastAlerts -> the same day-prefix wording is applied, '
        'since they all share _messageFor', () {
      final evening = DateTime(2024, 1, 1, 20);

      final waves = buildForecastAlerts(
        weather: const [],
        sea: [
          aSeaHourly(time: DateTime(2024, 1, 2, 9), waveHeight: 0.2),
          aSeaHourly(time: DateTime(2024, 1, 2, 10), waveHeight: 0.5),
        ],
        now: evening,
      );
      expect(waves.single.message, contains('tomorrow between'));

      final rain = buildForecastAlerts(
        weather: [
          aWeatherHourly(
            time: DateTime(2024, 1, 2, 9),
            rainChancePercent: moderateRainChancePercent - 5,
          ),
          aWeatherHourly(
            time: DateTime(2024, 1, 2, 10),
            rainChancePercent: moderateRainChancePercent + 5,
          ),
        ],
        sea: const [],
        now: evening,
      );
      expect(rain.single.message, contains('tomorrow between'));

      final current = buildForecastAlerts(
        weather: const [],
        sea: [
          aSeaHourly(time: DateTime(2024, 1, 2, 9), currentVelocity: 1.0),
          aSeaHourly(time: DateTime(2024, 1, 2, 10), currentVelocity: 3.5),
        ],
        now: evening,
      );
      expect(current.single.message, contains('tomorrow between'));
    });

    test('given a transition entirely in the past relative to now, even on '
        'a later calendar day, buildForecastAlerts -> still never shows it '
        '(day-prefixing never resurrects a past window)', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 2, 9), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 2, 10), windSpeed: 45),
        ],
        sea: const [],
        // Already past tomorrow 10:00 — both hours are in the past.
        now: DateTime(2024, 1, 2, 11),
      );

      expect(alerts, isEmpty);
    });

    test('given a clouds window that straddles midnight into tomorrow, '
        'buildForecastAlerts -> the "sky will close in by" side gets its '
        'own day word too, not just the "moving in" side', () {
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), weatherCode: 1),
          aWeatherHourly(time: DateTime(2024, 1, 2, 0), weatherCode: 61),
        ],
        sea: const [],
        now: now,
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Clouds moving in around 23:00, sky will close in by tomorrow '
        '00:00.',
      );
    });

    test("given now is right at a US spring-forward DST boundary (2024's "
        'started 2024-03-10, where local wall-clock time only advances 23 '
        'hours from one midnight to the next), buildForecastAlerts -> '
        'still says "tomorrow" for the very next day, not a weekday name '
        '(calendar-date comparison, not a 24h-duration one)', () {
      // Codifies the fix for a review comment on this PR: `_dayPhrase` used
      // to compare local-midnight `DateTime`s with `Duration.inDays`, which
      // is exactly 24h-wide; on a spring-forward day the real gap between
      // local midnights is 23 wall-clock hours, so `inDays` would read `0`
      // and mislabel tomorrow with its weekday name instead. `now` here is
      // deliberately on the DST boundary date itself.
      final alerts = buildForecastAlerts(
        weather: [
          aWeatherHourly(time: DateTime(2024, 3, 11, 9), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 3, 11, 10), windSpeed: 16),
        ],
        sea: const [],
        now: DateTime(2024, 3, 10, 8),
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Wind picks up tomorrow between 09:00 and 10:00.',
      );
    });

    test('given the pre-trigger baseline hour falls on the day before now '
        '(now has just ticked past midnight), buildForecastAlerts -> that '
        'side says "yesterday" instead of a weekday name that would read '
        'as a future day', () {
      final alerts = buildForecastAlerts(
        weather: [
          // A baseline hour late the previous day and a triggered hour
          // early today — a data gap wider than the usual 1-hour step,
          // but the windowing code pairs whatever two entries are
          // adjacent in the list regardless of the gap between them.
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 2, 1), windSpeed: 16),
        ],
        sea: const [],
        now: DateTime(2024, 1, 2, 0, 30),
      );

      expect(alerts, hasLength(1));
      expect(
        alerts.single.message,
        'Wind picks up between yesterday 23:00 and 01:00.',
      );
    });
  });

  group('buildNextHourNote (issue #229)', () {
    test('given a wind crossing between the current hour and the next, '
        'buildNextHourNote -> a note for it', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: h(8), windSpeed: 10),
          aWeatherHourly(time: h(9), windSpeed: 45),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNotNull);
      expect(note!.type, ForecastAlertType.wind);
      expect(note.start, h(8));
      expect(note.end, h(9));
    });

    test('given no notable change between the current hour and the next, '
        'buildNextHourNote -> null', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: h(8), windSpeed: 10),
          aWeatherHourly(time: h(9), windSpeed: 11),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNull);
    });

    test('given no hourly entry at or before now, buildNextHourNote -> null '
        '(nothing to anchor "the next hour" to yet)', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: h(9), windSpeed: 10),
          aWeatherHourly(time: h(10), windSpeed: 45),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNull);
    });

    test('given the only hourly entry at or before now is more than an hour '
        'stale, buildNextHourNote -> null instead of relabelling an old '
        'transition "Next hour"', () {
      final note = buildNextHourNote(
        weather: [
          // 2 hours before `now` — stale cached data, not "the current
          // hour". The crossing itself would otherwise fire (10 -> 45).
          aWeatherHourly(time: h(6), windSpeed: 10),
          aWeatherHourly(time: h(7), windSpeed: 45),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 9),
      );

      expect(note, isNull);
    });

    test('given the only hourly entry at or before now is exactly one hour '
        'stale, buildNextHourNote -> null (the boundary counts as stale)', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: h(7), windSpeed: 10),
          aWeatherHourly(time: h(8), windSpeed: 45),
        ],
        sea: const [],
        now: h(8), // exactly 1h after the "current" entry at h(7)
      );

      expect(note, isNull);
    });

    test('given the only hourly entry at or before now is just under an hour '
        'old, buildNextHourNote -> still builds the note (not stale)', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: h(7), windSpeed: 10),
          aWeatherHourly(time: h(8), windSpeed: 45),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 7, 59),
      );

      expect(note, isNotNull);
    });

    test('given a null reading on either side of the current/next hour pair, '
        'buildNextHourNote -> that rule is skipped, never treated as 0', () {
      final note = buildNextHourNote(
        weather: const [],
        sea: [
          aSeaHourly(time: h(8), waveHeight: null),
          aSeaHourly(time: h(9), waveHeight: 2.0),
        ],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNull);
    });

    test('given both a wind and a wave change for the same hour pair, '
        'buildNextHourNote -> picks the most severe one', () {
      final note = buildNextHourNote(
        weather: [
          // Moderate: rises by >= windRiseThresholdKmh without crossing.
          aWeatherHourly(time: h(8), windSpeed: 5),
          aWeatherHourly(time: h(9), windSpeed: 16),
        ],
        sea: [
          // High: crosses highWaveHeightM.
          aSeaHourly(time: h(8), waveHeight: 0.5),
          aSeaHourly(time: h(9), waveHeight: highWaveHeightM + 0.5),
        ],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNotNull);
      expect(note!.type, ForecastAlertType.waves);
      expect(note.severity, ForecastAlertSeverity.high);
    });

    test(
      'given the same inputs and now, buildNextHourNote -> is deterministic',
      () {
        final weather = [
          aWeatherHourly(time: h(8), windSpeed: 10),
          aWeatherHourly(time: h(9), windSpeed: 45),
        ];

        final first = buildNextHourNote(
          weather: weather,
          sea: const [],
          now: DateTime(2024, 1, 1, 8, 30),
        );
        final second = buildNextHourNote(
          weather: weather,
          sea: const [],
          now: DateTime(2024, 1, 1, 8, 30),
        );

        expect(first!.message, second!.message);
        expect(first.start, second.start);
        expect(first.end, second.end);
      },
    );

    test('given it is still shown after sunset, buildNextHourNote -> does not '
        'take a daylight parameter and is unaffected by time of day', () {
      // 22:00 -> 23:00, well after any plausible sunset, still produces a
      // note — buildNextHourNote has no daylight filtering at all.
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 22), windSpeed: 10),
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 45),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 22, 15),
      );

      expect(note, isNotNull);
    });

    test('given the current hour is just before midnight and the next hour '
        'is just after it, buildNextHourNote -> the message is day-prefixed '
        '(issue #252) so it does not read as today\'s stale hour', () {
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(time: DateTime(2024, 1, 1, 23), windSpeed: 5),
          aWeatherHourly(time: DateTime(2024, 1, 2, 0), windSpeed: 16),
        ],
        sea: const [],
        now: DateTime(2024, 1, 1, 23, 15),
      );

      expect(note, isNotNull);
      expect(note!.message, 'Wind picks up between 23:00 and tomorrow 00:00.');
    });

    test('given no explicit now, buildNextHourNote -> defaults to the real '
        'current time rather than ignoring every hour', () {
      final realNow = DateTime.now();
      final note = buildNextHourNote(
        weather: [
          aWeatherHourly(
            time: realNow.subtract(const Duration(minutes: 10)),
            windSpeed: 5,
          ),
          aWeatherHourly(
            time: realNow.add(const Duration(minutes: 50)),
            windSpeed: 45,
          ),
        ],
        sea: const [],
      );

      expect(note, isNotNull);
      expect(note!.start, realNow.subtract(const Duration(minutes: 10)));
      expect(note.type, ForecastAlertType.wind);
    });

    test('given current speed rising gradually over 2 hours with no single '
        'hour-to-hour step reaching ${currentRiseThresholdKmh}km/h, '
        'buildNextHourNote -> a note for it (the two-hour lookback)', () {
      final note = buildNextHourNote(
        weather: const [],
        sea: [
          aSeaHourly(time: h(7), currentVelocity: 1.0), // two hours back
          aSeaHourly(time: h(8), currentVelocity: 2.1), // +1.1, under
          aSeaHourly(time: h(9), currentVelocity: 3.3), // +1.2, under
          // but hour 9 vs hour 7 (two back) is +2.3, over threshold
        ],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNotNull);
      expect(note!.type, ForecastAlertType.current);
      expect(note.severity, ForecastAlertSeverity.moderate);
      expect(note.start, h(8));
      expect(note.end, h(9));
    });

    test('given the current direction transitions into awayFromShore '
        'between the current hour and the next, buildNextHourNote -> a '
        'high-severity note for it (issue #490)', () {
      final note = buildNextHourNote(
        weather: const [],
        sea: [
          aSeaHourly(time: h(8), currentDirection: 0), // alongShore
          aSeaHourly(time: h(9), currentDirection: 90), // -> awayFromShore
        ],
        seawardBearingDegrees: 90,
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNotNull);
      expect(note!.type, ForecastAlertType.current);
      expect(note.severity, ForecastAlertSeverity.high);
    });

    test('given seawardBearingDegrees is null, buildNextHourNote -> no '
        'away-from-shore note is built', () {
      final note = buildNextHourNote(
        weather: const [],
        sea: [
          aSeaHourly(time: h(8), currentDirection: 0),
          aSeaHourly(time: h(9), currentDirection: 90),
        ],
        now: DateTime(2024, 1, 1, 8, 30),
      );

      expect(note, isNull);
    });
  });
}
