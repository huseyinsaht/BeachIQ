import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/beach.dart';
import '../../data/models/depth_profile.dart';
import '../../data/models/measured_nearshore_depth.dart';
import '../../data/models/place.dart';
import '../../data/models/sea_condition.dart';
import '../../data/models/weather_code.dart';
import '../../data/models/weather_condition.dart';
import '../../data/repositories/weather_repository.dart';
import '../../data/selected_location_prefs_keys.dart';
import '../../data/services/bathymetry_service.dart';
import '../../data/services/device_location_service.dart';
import '../../data/services/measured_depth_repository.dart';
import '../../data/services/reverse_geocoding_service.dart';
import '../../logic/beach_gear_advisor.dart';
import '../../logic/beach_surface.dart';
import '../../logic/daily_outlook.dart';
import '../../logic/forecast_alerts.dart';
import '../../logic/providers/condition_alert_dispatcher.dart';
import '../../logic/providers/depth_provider.dart';
import '../../logic/providers/favorites_provider.dart';
import '../../logic/providers/marine_provider.dart';
import '../../logic/providers/nearby_beaches_provider.dart';
import '../../logic/providers/place_search_provider.dart';
import '../../logic/providers/unit_preferences_provider.dart';
import '../../logic/providers/weather_provider.dart';
import '../../logic/rain_status.dart';
import '../../logic/shallow_entry.dart';
import '../../logic/shallow_entry_status.dart';
import '../../logic/swim_suitability.dart';
import '../../logic/unit_preferences.dart';
import '../../logic/uv_band.dart';
import '../../logic/wave_shore_relation.dart';
import '../../logic/wind_status.dart';
import '../navigation/detail_routes.dart';
import '../widgets/beach_result_card.dart';
import '../widgets/cloud_backdrop.dart';
import '../widgets/forecast_alert_list.dart';
import '../widgets/hourly_forecast_item.dart';
import '../widgets/location_map_card.dart';
import '../widgets/search_field.dart';
import '../widgets/stat_tile.dart';
import '../widgets/stat_tile_group.dart';
import '../widgets/swim_suggestion_pill.dart';
import 'compare_beaches_screen.dart';
import 'forecast_screen.dart';
import 'search_screen.dart';

const String _noData = 'No data';

/// Maps a compass bearing (degrees clockwise from true north, any range —
/// callers may pass values outside 0-360, e.g. close to a wrap-around like
/// 350 -> 360) to its nearest 8-point cardinal label, for the Current
/// group's direction tiles (issue #251, moved here from the pre-#251
/// `SeaConditionsRow`).
///
/// Boundaries sit at the midpoints between points (22.5° wide either side
/// of N/NE/E/.../NW), so e.g. 350° (within 10° of north) resolves to "N".
String _seaCardinalLabel(double degrees) {
  const points = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  final normalized = ((degrees % 360) + 360) % 360;
  final index = ((normalized + 22.5) / 45).floor() % 8;
  return points[index];
}

/// Formats [waveDirectionDegrees] per [SeaCondition.waveDirection]'s
/// meteorological "coming from" convention, e.g. `"from NW"`.
String _seaWaveDirectionLabel(double? waveDirectionDegrees) {
  if (waveDirectionDegrees == null) return _noData;
  return 'from ${_seaCardinalLabel(waveDirectionDegrees)}';
}

/// Formats [currentDirectionDegrees] per [SeaCondition.currentDirection]'s
/// oceanographic "flowing toward" convention, e.g. `"toward SE"`.
String _seaCurrentDirectionLabel(double? currentDirectionDegrees) {
  if (currentDirectionDegrees == null) return _noData;
  return 'toward ${_seaCardinalLabel(currentDirectionDegrees)}';
}

String _formatSeaWaveHeight(double? meters, UnitSystem unitSystem) {
  if (meters == null) return _noData;
  return formatWaveHeight(meters, unitSystem);
}

String _formatSeaWaterTemperature(double? celsius, UnitSystem unitSystem) {
  if (celsius == null) return _noData;
  return formatTemperature(celsius, unitSystem);
}

String _formatSeaCurrentSpeed(double? kmh, UnitSystem unitSystem) {
  if (kmh == null) return _noData;
  return formatWindSpeed(kmh, unitSystem);
}

/// The short suffix shown under the current-direction tile's value once a
/// [ShoreRelation] is known (i.e. a seaward bearing was derived for the
/// selected beach). [ShoreRelation.awayFromShore] gets a stronger warning
/// ("stay close!") since it signals drift-out/rip-current risk — per issue
/// #251, this is the Current group's own "status word" for that tile (the
/// wave-direction tile has no defined status at all and shows no third
/// line, matching every other no-status metric in this grid).
String _shoreRelationLabel(ShoreRelation relation) {
  switch (relation) {
    case ShoreRelation.towardShore:
      return '(towards shore)';
    case ShoreRelation.awayFromShore:
      return '(away from shore — stay close!)';
    case ShoreRelation.alongShore:
      return '(along shore)';
  }
}

/// A location/display-name pair restored from `SharedPreferences` by
/// [_HomeScreenState._restoreSelectedLocation].
class _SavedLocation {
  const _SavedLocation(this.point, this.displayName);

  final LatLng point;
  final String displayName;
}

const Distance _distance = Distance();

/// The entry of [beaches] whose `(latitude, longitude)` is closest to
/// [point] by real distance, or null when [beaches] is empty.
/// `NearbyBeachesProvider.beaches` carries no distance ordering of its own
/// (Overpass returns elements in element-id order, not by distance), so
/// this must be computed explicitly rather than assumed from list order.
Beach? _nearestBeachTo(List<Beach> beaches, LatLng point) {
  Beach? nearest;
  var nearestMeters = double.infinity;
  for (final beach in beaches) {
    final meters = _distance(point, LatLng(beach.latitude, beach.longitude));
    if (meters < nearestMeters) {
      nearestMeters = meters;
      nearest = beach;
    }
  }
  return nearest;
}

/// The floating +/- zoom buttons (issue #284): moves [controller] by
/// [delta] zoom levels around its current center, clamped to
/// [kLocationMapMinZoom]/[kLocationMapMaxZoom] — the same floor
/// `LocationMapCard` itself already enforces via `MapOptions.minZoom` (now
/// also `maxZoom`), so these buttons can never drive the camera somewhere a
/// pinch gesture couldn't. A no-op before the underlying `FlutterMap` has
/// rendered at least once (e.g. still on the full-screen loading/error
/// shell, where these buttons aren't shown anyway): [MapController.camera]
/// throws a plain `Exception` in that case (flutter_map's own
/// implementation, not a `LateInitializationError`), which `on Exception`
/// below catches. Top-level (not a `_HomeScreenState` method) so it's
/// directly unit-testable against a real, unattached `MapController`
/// without needing a rendered `FlutterMap`.
void zoomMapBy(MapController controller, double delta) {
  try {
    final camera = controller.camera;
    final nextZoom = (camera.zoom + delta).clamp(
      kLocationMapMinZoom,
      kLocationMapMaxZoom,
    );
    controller.move(camera.center, nextZoom);
  } on Exception {
    // Not attached yet — nothing to zoom.
  }
}

/// Formats a temperature per [unitSystem]. Metric keeps today's exact
/// bare-degree style (no unit letter); imperial converts via
/// [celsiusToFahrenheit] and appends "F" so the active system stays
/// legible, matching [formatWindSpeed]'s existing km/h-vs-mph suffix.
String _formatTemperature(double? celsius, UnitSystem unitSystem) {
  if (celsius == null) return '--°';
  if (unitSystem == UnitSystem.imperial) {
    return '${celsiusToFahrenheit(celsius).round()}°F';
  }
  return '${celsius.round()}°';
}

/// The wind speed stat tile's headline number alone (no unit) — the unit
/// is a separate [StatTile.unit] run (see [_windSpeedUnit]).
String _formatWindSpeedValue(double? kmh, UnitSystem unitSystem) {
  if (kmh == null) return _noData;
  final displayValue = unitSystem == UnitSystem.imperial ? kmhToMph(kmh) : kmh;
  return displayValue.round().toString();
}

/// The wind speed stat tile's unit, or null when there is no reading to
/// attach it to (the tile then shows the bare "No data" placeholder with
/// no unit at all).
String? _windSpeedUnit(double? kmh, UnitSystem unitSystem) {
  if (kmh == null) return null;
  return unitSystem == UnitSystem.imperial ? 'mph' : 'km/h';
}

/// Opens the Home screen's map-card overflow ("...") menu (#158): a
/// "Beaches" entry that always opens [SearchScreen] (the old standalone,
/// non-editable "Enter cities" entry point this replaces), plus a "Units"
/// entry when [unitPreferencesProvider] is supplied and an "Alerts" entry
/// when [conditionAlertDispatcher] is supplied (issue #267).
Future<void> _showMapOverflowMenu(
  BuildContext context, {
  required VoidCallback onBeaches,
  VoidCallback? onUseMyLocation,
  UnitPreferencesProvider? unitPreferencesProvider,
  ConditionAlertDispatcher? conditionAlertDispatcher,
  VoidCallback? onCompare,
}) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('map-overflow-beaches'),
              leading: const Icon(Icons.beach_access),
              title: const Text('Beaches'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onBeaches();
              },
            ),
            // Issue #274: compares 2-3 favorite/nearby beaches side by
            // side. Null (no `onCompare` supplied) hides the entry, the
            // same optional pattern as "Use my location"/"Units" below.
            if (onCompare != null)
              ListTile(
                key: const Key('map-overflow-compare'),
                leading: const Icon(Icons.compare_arrows),
                title: const Text('Compare beaches'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  onCompare();
                },
              ),
            // Issue #254: an explicit, opt-in action — tapping this is the
            // *only* thing that ever triggers a location-permission
            // prompt; it never happens on app start. Null (no
            // `deviceLocationService` supplied, see `_HomeScreenState`)
            // hides the entry entirely, the same optional pattern as the
            // "Units" entry below.
            if (onUseMyLocation != null)
              ListTile(
                key: const Key('map-overflow-use-my-location'),
                leading: const Icon(Icons.my_location),
                title: const Text('Use my location'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  onUseMyLocation();
                },
              ),
            if (unitPreferencesProvider != null)
              ListTile(
                key: const Key('map-overflow-units'),
                leading: const Icon(Icons.straighten),
                title: const Text('Units'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showUnitSystemSheet(context, unitPreferencesProvider);
                },
              ),
            // Issue #267: lets a user silence the "conditions turned
            // favorable" notification (#221) without denying the OS
            // notification permission outright. `StatefulBuilder` keeps the
            // switch's visual state in sync with itself immediately on tap
            // — `ConditionAlertDispatcher` is a plain class, not a
            // `ChangeNotifier`, so nothing else would trigger a rebuild of
            // this sheet.
            if (conditionAlertDispatcher != null)
              StatefulBuilder(
                builder: (sbContext, setSheetState) {
                  return ListTile(
                    key: const Key('map-overflow-alerts'),
                    leading: const Icon(Icons.notifications_outlined),
                    title: const Text('Alerts'),
                    trailing: Switch(
                      key: const Key('map-overflow-alerts-switch'),
                      value: conditionAlertDispatcher.alertsEnabled,
                      onChanged: (value) {
                        setSheetState(() {
                          unawaited(
                            conditionAlertDispatcher.setAlertsEnabled(value),
                          );
                        });
                      },
                    ),
                  );
                },
              ),
          ],
        ),
      );
    },
  );
}

/// Opens a small bottom sheet to switch between metric and imperial units,
/// the "small toggle entry point" added to [_showMapOverflowMenu] above (an
/// identical copy of this lives in `search_screen.dart` for its own
/// header's overflow menu, matching this codebase's existing convention of
/// small per-file duplication over a shared presentation/main.dart
/// dependency).
Future<void> _showUnitSystemSheet(
  BuildContext context,
  UnitPreferencesProvider provider,
) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) {
      return SafeArea(
        child: RadioGroup<UnitSystem>(
          groupValue: provider.unitSystem,
          onChanged: (value) {
            if (value != null) provider.setUnitSystem(value);
            Navigator.of(sheetContext).pop();
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in UnitSystem.values)
                RadioListTile<UnitSystem>(
                  title: Text(
                    option == UnitSystem.metric
                        ? 'Metric (m, °C, km/h)'
                        : 'Imperial (ft, °F, mph)',
                  ),
                  value: option,
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Issue #274: lets the user check 2-3 of [candidates] (already sorted
/// favorites-first by the caller) to compare, with a star marking which
/// ones [favoritesProvider] has favorited. Resolves to the checked
/// beaches on "Compare", or `null` if dismissed without confirming.
/// `StatefulBuilder` keeps the checkboxes' and the "Compare" button's
/// enabled state in sync with each tap, the same pattern
/// `_showMapOverflowMenu`'s "Alerts" switch above uses.
Future<List<Beach>?> _showCompareSelectionSheet(
  BuildContext context,
  List<Beach> candidates,
  FavoritesProvider favoritesProvider,
) {
  final selected = <Beach>{};
  return showModalBottomSheet<List<Beach>>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) {
      return StatefulBuilder(
        builder: (sbContext, setSheetState) {
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sbContext).size.height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Pick 2-3 beaches to compare',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final beach in candidates)
                          // Unique per beach: two beaches may share a name
                          // (e.g. "Unnamed beach"), and duplicate sibling
                          // keys crash the list (found on a real device).
                          KeyedSubtree(
                            key: ValueKey(beachIdentityKey(beach)),
                            child: CheckboxListTile(
                              key: Key('compare-select-${beach.name}'),
                              value: selected.contains(beach),
                              secondary: favoritesProvider.isFavorite(beach)
                                  ? const Icon(Icons.star, color: Colors.amber)
                                  : null,
                              title: Text(beach.name),
                              subtitle: Text(beach.city),
                              onChanged: (checked) {
                                setSheetState(() {
                                  if (checked == true && selected.length < 3) {
                                    selected.add(beach);
                                  } else if (checked == false) {
                                    selected.remove(beach);
                                  }
                                });
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        key: const Key('compare-select-confirm'),
                        onPressed: selected.length < 2
                            ? null
                            : () => Navigator.of(
                                sheetContext,
                              ).pop(selected.toList()),
                        child: const Text('Compare'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// The rain chance stat tile's headline number alone (no "%" unit — that
/// is a separate [StatTile.unit] run).
String _formatPercentValue(double? percent) {
  if (percent == null) return _noData;
  return percent.round().toString();
}

/// The rain chance stat tile's unit, or null when there is no reading.
String? _percentUnit(double? percent) => percent == null ? null : '%';

/// The UV index stat tile's headline number — UV index has no unit,
/// matching `uv_index_detail_screen.dart`'s own hero value.
String _formatUvIndex(double? uv) {
  if (uv == null) return _noData;
  return uv.toStringAsFixed(1);
}

/// Maps an Open-Meteo WMO weather code to an hourly-row icon, grouping
/// codes into the same rough categories as [weatherCodeDescription].
IconData _iconForWeatherCode(int code) {
  if (code == 0 || code == 1) return Icons.wb_sunny;
  if (code == 2) return Icons.wb_cloudy;
  if (code == 3) return Icons.cloud;
  if (code == 45 || code == 48) return Icons.foggy;
  if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) {
    return Icons.grain;
  }
  if (code >= 71 && code <= 86) return Icons.ac_unit;
  if (code == 95 || code == 96 || code == 99) return Icons.thunderstorm;
  return Icons.wb_cloudy;
}

/// The first hourly entry is labelled "Now" (it's the closest forecast
/// point to the current time); later entries show their clock hour.
String _hourLabel(DateTime time, {required bool isFirst}) {
  if (isFirst) return 'Now';
  final hour = time.hour;
  final period = hour >= 12 ? 'PM' : 'AM';
  final displayHour = hour % 12 == 0 ? 12 : hour % 12;
  return '$displayHour$period';
}

/// Open-Meteo's `hourly` section returns a full day of entries starting at
/// local midnight, not from the current time — so `list.first` is usually
/// hours in the past by the time this renders. Slices down to the entry
/// matching (or immediately preceding) [now] onward, capped to the next
/// [max] entries. Assumes [list] is sorted ascending by time, as the API
/// returns it.
///
/// Issue #273: `forecast_days=14` makes both `WeatherCondition.hourly` and
/// `SeaCondition.hourly` span up to 14 days instead of the previous ~7, so
/// every near-term-only consumer of the raw hourly series (the hourly row,
/// `buildForecastAlerts`, `buildNextHourNote`) must go through this cap —
/// otherwise a threshold crossing many days out would read as an "upcoming"
/// heads-up. The actual multi-day outlook reads `dailyForecast` instead, a
/// separate array, so it is unaffected by this cap.
List<T> _upcomingEntries<T>(
  List<T> list,
  DateTime now,
  DateTime Function(T) timeOf, {
  int max = 24,
}) {
  if (list.isEmpty) return list;
  var startIndex = 0;
  for (var i = 0; i < list.length; i++) {
    if (timeOf(list[i]).isAfter(now)) break;
    startIndex = i;
  }
  final upcoming = list.sublist(startIndex);
  return upcoming.length > max ? upcoming.sublist(0, max) : upcoming;
}

List<WeatherHourly> _upcomingHourly(List<WeatherHourly> hourly, DateTime now) =>
    _upcomingEntries(hourly, now, (h) => h.time);

/// The Home / location-detail screen, per docs/design.md § "Screen: Home /
/// location detail": a header, condition row, [LocationMapCard], a smart
/// suggestion pill, a 2x2 [StatTile] grid, and a scrollable hourly row of
/// [HourlyForecastItem]s.
///
/// Issue #289 (Vaen decision 2026-10-08): the full per-type alert list and
/// the "7-14 day outlook" no longer render on Home at all. Between the pill
/// and the Sea section/stat grid sits at most one note — the single
/// next-hour note from `buildNextHourNote` (#229), rendered via
/// [ForecastAlertList] with an empty `alerts` list, hidden entirely (no
/// gap) when there is none — and the expanded sheet ends with a single
/// "Forecast and 7-14 day outlook" row. Both open [ForecastScreen], which
/// shows the full, severity-sorted alert list (`buildForecastAlerts`) and
/// the day-by-day outlook (`buildDailyOutlook`) that used to live here.
///
/// The header, stat grid and hourly row are bound to [WeatherProvider]'s
/// data, fetched for the currently *selected* location (#157): a point the
/// user picked on [LocationMapCard] or restored from a previous session via
/// `SharedPreferences`, never a fixed city — Çeşme is only the first-run
/// default before anything has ever been picked. [MarineProvider] drives
/// the loading/error states (#69) and, once loaded, the [SeaConditionsRow]
/// under the smart suggestion pill (#163).
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.tileProvider,
    this.marineProvider,
    this.weatherProvider,
    this.unitPreferencesProvider,
    this.nearbyBeachesProvider,
    this.placeSearchProvider,
    this.depthProvider,
    this.measuredDepthRepository,
    this.deviceLocationService,
    this.reverseGeocodingService,
    this.conditionAlertDispatcher,
    this.compareWeatherRepository,
    this.compareBathymetryService,
    this.now,
    this.sheetController,
  });

  /// Overridable so widget tests can avoid hitting the real tile network.
  final TileProvider? tileProvider;

  /// Drives the loading/error states below. Null (the default for any
  /// existing call site that doesn't pass one) renders the normal loaded
  /// layout, unchanged from before.
  final MarineProvider? marineProvider;

  /// Drives the header, stat grid and hourly row's real values. Null (the
  /// default) renders every value as "No data"/"--°" instead of fetching.
  final WeatherProvider? weatherProvider;

  /// Drives the metric/imperial unit toggle, formatting the header/hourly
  /// temperatures and the wind speed stat tile accordingly. Null (the
  /// default) hides the map card's overflow toggle and renders every
  /// value in metric, unchanged from before.
  final UnitPreferencesProvider? unitPreferencesProvider;

  /// Drives the map card's tap-to-pick/beach overlay and is forwarded to
  /// `SearchScreen` for its real results list. Null (the default) disables
  /// tap-to-pick on the map and falls back to the static placeholder beach
  /// list on Search, unchanged from before.
  final NearbyBeachesProvider? nearbyBeachesProvider;

  /// Forwarded to `SearchScreen` for its real-place search ("Places"
  /// section). Null (the default) hides that section on Search, unchanged
  /// from before.
  final PlaceSearchProvider? placeSearchProvider;

  /// Drives the water-depth / shallow-entry stat tile (issue #217) and its
  /// detail screen. Null (the default for any existing call site that
  /// doesn't pass one) renders the tile as "No data" and disables the
  /// underlying fetch, unchanged from any other optional provider here.
  final DepthProvider? depthProvider;

  /// On-site nearshore depth measurements for the Water depth detail
  /// screen (issue #390). Null (as in most tests) means none.
  final MeasuredDepthRepository? measuredDepthRepository;

  /// Drives the map card overflow menu's "Use my location" action (issue
  /// #254). Null (the default for any existing call site that doesn't
  /// pass one, e.g. most widget/integration tests) hides that entry
  /// entirely, unchanged from before this action existed — never prompts
  /// for location permission on its own.
  final DeviceLocationService? deviceLocationService;

  /// Resolves a real place name for a device-location pick and for a plain
  /// map tap (issue #254), replacing `location_map_card.dart`'s coordinate-
  /// label fallback whenever it succeeds. Null (the default for any
  /// existing call site that doesn't pass one) leaves both picks showing
  /// [formatCoordinates], unchanged from before #254.
  final ReverseGeocodingService? reverseGeocodingService;

  /// Drives the map card overflow menu's "Alerts" switch (issue #267),
  /// which turns the "conditions turned favorable" notification (#221) on
  /// or off. Null (the default for any existing call site that doesn't
  /// pass one, e.g. most widget/integration tests) hides that entry
  /// entirely, unchanged from before this toggle existed.
  final ConditionAlertDispatcher? conditionAlertDispatcher;

  /// Drives the wind/swim-score columns on [CompareBeachesScreen] (issue
  /// #274) -- a separate instance from [weatherProvider] since Compare
  /// fetches weather for 2-3 *other* beaches, not the single selected
  /// location. Null (the default, e.g. most widget/integration tests)
  /// shows "No data" for those columns instead of fetching, same pattern
  /// as every other optional provider/service here.
  final WeatherRepository? compareWeatherRepository;

  /// Drives the depth column on [CompareBeachesScreen] (issue #274),
  /// separate from [depthProvider] for the same reason
  /// [compareWeatherRepository] is separate from [weatherProvider]. Null
  /// (the default) shows "No data" for that column instead of fetching.
  final BathymetryService? compareBathymetryService;

  /// Overridable "current time" source for the hourly row's start-of-list
  /// trimming (see [_upcomingHourly]), so widget tests can pin it instead
  /// of depending on the real clock. Defaults to [DateTime.now].
  final DateTime Function()? now;

  /// Issue #284's map-first layout: drives the draggable bottom sheet
  /// holding the selected location's details. Overridable so a widget test
  /// can force the sheet open/closed deterministically (`jumpTo`/`animateTo`)
  /// instead of simulating a real drag gesture, the same reason
  /// [tileProvider]/[mapController]-style overrides exist elsewhere on this
  /// screen. Null (the default) makes this screen own and dispose its own
  /// controller.
  final DraggableScrollableController? sheetController;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _bgBase = Color(0xFF0D1220);
  static const _bgGradientBottom = Color(0xFF2A3145);
  static const _textPrimary = Color(0xFFFFFFFF);
  static const _textSecondary = Color(0xFF8B93A6);
  // docs/design.md `color.warning` — the same red used for the
  // away-from-shore shore-relation label, reused here for the Sea
  // section's inline error (see [_buildSectionError]).
  static const _colorWarning = Color(0xFFEF5350);
  // `location_map_card.dart`'s own `_textOnPaper` — reused here (issue
  // #284) for the floating search field's results panel, which now lives
  // on this screen instead of inside that widget's docked bar.
  static const _mapTextOnPaper = Color(0xFF2E3057);

  /// The first-run default, per docs/design.md — used only until the user
  /// has ever picked a location (on the map or via search) or one was
  /// restored from a previous session; see [_restoreSelectedLocation].
  static final _cesmeDefault = const LatLng(38.3220, 26.3260);
  static const _cesmeDefaultName = 'Çeşme, İzmir';

  /// The location every fetch (weather, marine, nearby beaches) and the
  /// header/map-card place name are bound to. Starts at [_cesmeDefault] and
  /// is replaced either by a restored pick (see [_restoreSelectedLocation])
  /// shortly after the first frame, or by the user tapping the map (see
  /// [_handleLocationPicked]) — never read back to [_cesmeDefault] once
  /// either of those has happened.
  LatLng _selectedLocation = _cesmeDefault;
  String _placeName = _cesmeDefaultName;

  /// The header's secondary line (issue #253) — the selected point's
  /// formatted coordinates, shown under [_placeName] only when they add
  /// real information. [_placeName] already IS [formatCoordinates] for a
  /// bare map tap (no reverse geocoding — see #254), so this returns `null`
  /// in that case rather than repeating the same text twice.
  String? get _headerSubtitle {
    final coordinates = formatCoordinates(_selectedLocation);
    return coordinates == _placeName ? null : coordinates;
  }

  /// The beach last picked from `SearchScreen`'s results (#214), shown
  /// highlighted on the map and as a compact info row below it. Cleared by
  /// any other kind of pick (a bare map tap, an in-map-card place search) —
  /// see [_handleLocationPicked] — since those no longer point at this
  /// specific beach.
  Beach? _selectedBeach;

  /// Guards [_openSearch] against a fast double-tap pushing two
  /// `SearchScreen`s while the first tap's `SharedPreferences.getInstance()`
  /// await is still pending.
  bool _openingSearch = false;

  /// Same guard as [_openingSearch], for [_openCompareSelection] (issue
  /// #274).
  bool _openingCompare = false;

  /// True once [build] has ever seen [MarineProvider.currentData] non-null
  /// for this screen instance. The full-screen loading/error shell (see
  /// [build]) is only for the very first load, before anything has ever
  /// been shown — a later map pick re-fetching for a new location must
  /// keep the header/map card on screen (with the new place name already
  /// visible) instead of tearing the whole screen down again (#213).
  bool _hasLoadedOnce = false;

  /// The beach [widget.depthProvider] was last asked to fetch a depth
  /// profile for (via [_maybeFetchDepthProfile], called every [build]) —
  /// `null` covers both "nothing picked yet" and "no beach to key a
  /// transect off of". Tracked so a fetch is only actually kicked off once
  /// per distinct beach rather than once per rebuild; [DepthProvider]
  /// itself also de-dupes by the same `isSameBeach` identity as a second
  /// line of defense.
  Beach? _depthRequestedBeach;

  /// Bumped on every new pick (map tap, device location, beach pick,
  /// restore) so [_resolvePlaceName]'s async reverse-geocode result can
  /// tell whether it's still resolving the *current* pick before applying
  /// itself — a stale lookup for an earlier point must never overwrite a
  /// newer pick's name, mirroring [DepthProvider]'s own request-token
  /// pattern.
  int _placeNameRequestToken = 0;

  // Issue #284: the map-first layout shares one `MapController` between
  // this screen's own floating +/- zoom buttons and the full-screen
  // `LocationMapCard` underneath, so a button press actually moves the same
  // camera the map renders (mirroring `LocationMapCard.mapController`'s own
  // "shared controller" pattern).
  final MapController _mapController = MapController();

  /// The draggable bottom sheet's own fractional size (0..1 of the screen
  /// height), per docs/design.md's "Layout decision" — collapsed shows the
  /// place name/temperature/pill/next alert/Sea tiles/hint, expanded adds
  /// everything else. `widget.sheetController`, when supplied, lets a
  /// widget test drive this deterministically (`jumpTo`/`animateTo`)
  /// instead of simulating a real drag.
  late final DraggableScrollableController _sheetController =
      widget.sheetController ?? DraggableScrollableController();

  static const double _sheetMinSize = 0.34;
  static const double _sheetMaxSize = 0.90;

  /// Fixed footprint of the Sea section's loading/error placeholder (see
  /// [_buildSectionLoading] and [_buildSectionError]), shared by both call
  /// sites below so they can't drift apart and re-introduce the layout
  /// jump between the loading and error states that this constant fixes.
  static const double _seaSectionPlaceholderHeight = 40;

  /// The fractional size above which the sheet is considered "expanded"
  /// (see [_sheetExpanded]) — roughly the midpoint between
  /// [_sheetMinSize]/[_sheetMaxSize], so a small drag off either resting
  /// size doesn't flicker between states.
  static const double _sheetExpandThreshold =
      (_sheetMinSize + _sheetMaxSize) / 2;

  /// Whether the sheet currently shows its expanded content (Current/Air
  /// groups, hourly row, 7-14 day outlook) or just its collapsed content
  /// (place name, temperature, pill, next alert, Sea group, hint) — kept as
  /// its own flag (rather than inferred inline from the sheet's raw size on
  /// every build) so the expanded/collapsed *content* only swaps at
  /// [_sheetExpandThreshold], not on every pixel of drag.
  bool _sheetExpanded = false;

  /// The text currently typed into the floating search field (issue #284,
  /// replacing the former in-map-card search icon's own `_searchQuery`) —
  /// drives [_buildSearchResults]' loading/empty/error/loaded states
  /// exactly as that in-map-card search did.
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    widget.marineProvider?.addListener(_onProviderChanged);
    widget.weatherProvider?.addListener(_onProviderChanged);
    widget.unitPreferencesProvider?.addListener(_onProviderChanged);
    _sheetController.addListener(_onSheetSizeChanged);
    // Needed so the Sea section's shore-relation bearing (derived from
    // nearbyBeachesProvider.beaches, see seawardBearingDegrees below)
    // actually appears once the beaches list resolves — without this,
    // HomeScreen never rebuilds after the async pickLocation() call below
    // completes. The same resolved beach list is also what the water-depth
    // tile (#217) keys its own fetch off of (see
    // [_maybeFetchDepthProfile]).
    widget.nearbyBeachesProvider?.addListener(_onProviderChanged);
    widget.depthProvider?.addListener(_onProviderChanged);
    // Deferred to after the first frame: HomeScreen is built inside the
    // Consumer2<MarineProvider, WeatherProvider> that also listens to
    // WeatherProvider (see MarineApp), so calling fetchData synchronously
    // here would notify that ancestor while it is still building this very
    // subtree ("setState()/markNeedsBuild() called during build").
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      _SavedLocation? restored;
      try {
        restored = await _restoreSelectedLocation();
      } catch (_) {
        // A persisted pick is a nice-to-have, not essential: if
        // SharedPreferences itself is unavailable, the screen must still
        // load real data for the Çeşme default below rather than fail to
        // fetch anything at all.
        restored = null;
      }
      if (!mounted) return;
      if (restored != null) {
        setState(() {
          _selectedLocation = restored!.point;
          _placeName = restored.displayName;
        });
      }
      // Fire-and-forget: this screen doesn't need to wait on the refresh
      // before continuing, and any failure already surfaces through
      // weatherProvider's own error state.
      unawaited(
        widget.weatherProvider?.fetchData(
          _selectedLocation.latitude,
          _selectedLocation.longitude,
        ),
      );
      widget.nearbyBeachesProvider?.pickLocation(_selectedLocation);
    });
  }

  /// Reads back a location saved by [_persistSelectedLocation] in an
  /// earlier session, or null on a first run (nothing saved yet) — in which
  /// case [_cesmeDefault] stays as-is.
  Future<_SavedLocation?> _restoreSelectedLocation() async {
    final prefs = await SharedPreferences.getInstance();
    final lat = prefs.getDouble(selectedLocationLatPrefsKey);
    final lon = prefs.getDouble(selectedLocationLonPrefsKey);
    if (lat == null || lon == null) return null;
    final point = LatLng(lat, lon);
    final name =
        prefs.getString(selectedLocationNamePrefsKey) ??
        formatCoordinates(point);
    return _SavedLocation(point, name);
  }

  /// Persists [point]/[displayName] so [_restoreSelectedLocation] brings
  /// the same pick back on the next app start (acceptance criterion: "The
  /// last picked location survives an app restart").
  Future<void> _persistSelectedLocation(
    LatLng point,
    String displayName,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(selectedLocationLatPrefsKey, point.latitude);
      await prefs.setDouble(selectedLocationLonPrefsKey, point.longitude);
      await prefs.setString(selectedLocationNamePrefsKey, displayName);
    } catch (_) {
      // Persisting the pick is a nice-to-have (the restart acceptance
      // criterion) — a failure here must never affect the live pick
      // itself, which has already updated and re-fetched above.
    }
  }

  /// [LocationMapCard.onLocationPicked]: a user tap re-centers the whole
  /// screen on the new point — the header, weather, marine data, hourly row
  /// and nearby-beaches overlay all re-fetch for it instead of staying on
  /// whatever was shown before (#157's main acceptance criterion).
  void _handleLocationPicked(LatLng point, String displayName) {
    final token = ++_placeNameRequestToken;
    setState(() {
      _selectedLocation = point;
      _placeName = displayName;
      // Neither a bare map tap nor an in-map-card place search names a
      // specific beach — #214's highlight/info row is only for a beach
      // explicitly picked from `SearchScreen`'s results (_handleBeachPicked
      // below), so any other kind of pick must drop it.
      _selectedBeach = null;
    });
    unawaited(_fetchWeatherAndMarine(point));
    unawaited(_persistSelectedLocation(point, displayName));
    // nearbyBeachesProvider.pickLocation(point) is already called directly
    // by LocationMapCard's own tap handler (it holds the provider itself);
    // calling it again here would just restart its debounce for no reason.
    //
    // Issue #254: a place-search result already carries a real looked-up
    // name, so reverse geocoding is only worth attempting when [displayName]
    // is still the bare coordinate fallback (a plain map tap or a device-
    // location pick, both of which hand this `formatCoordinates(point)`).
    if (displayName == formatCoordinates(point)) {
      unawaited(_resolvePlaceName(point, token));
    }
  }

  /// Issue #254: looks up a real display name for [point] via
  /// [widget.reverseGeocodingService] and, if it resolves to a usable name
  /// before a newer pick supersedes [token] (see [_placeNameRequestToken]),
  /// upgrades [_placeName] from its coordinate-label fallback — without
  /// blocking [_handleLocationPicked]'s own weather/marine fetch, which
  /// has already started independently of this. A `null` result (any
  /// failure — see `ReverseGeocodingService`) leaves [_placeName] exactly
  /// as it was: the coordinate label, never a fabricated name.
  Future<void> _resolvePlaceName(LatLng point, int token) async {
    final service = widget.reverseGeocodingService;
    if (service == null) return;
    String? resolved;
    try {
      resolved = await service.resolveName(point.latitude, point.longitude);
    } catch (_) {
      resolved = null;
    }
    if (!mounted || resolved == null) return;
    if (token != _placeNameRequestToken) return; // superseded by a newer pick
    setState(() => _placeName = resolved!);
    unawaited(_persistSelectedLocation(point, resolved));
  }

  /// Issue #254's "Use my location" action: the map card overflow menu's
  /// only entry that may ever prompt for location permission, and only
  /// because the user just tapped it. On success, treats the device
  /// position exactly like a map pick ([_handleLocationPicked]: header,
  /// weather, marine data, persistence); unlike a map tap, it must also
  /// call `nearbyBeachesProvider.pickLocation` itself — nothing else does,
  /// since this pick didn't come from `LocationMapCard`'s own tap handler
  /// (matching [_handleBeachPicked]'s same explicit call for the same
  /// reason). On failure (permission denied, service off, or any other
  /// platform error) keeps the current pick untouched and shows a short,
  /// non-blocking message instead — never invents a position.
  Future<void> _handleUseMyLocation(BuildContext context) async {
    final service = widget.deviceLocationService;
    if (service == null) return;
    final result = await service.getCurrentLocation();
    if (!context.mounted) return;
    if (!result.isSuccess) {
      // DeviceLocationResult's own invariant (position xor failure) makes
      // failure non-null here.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_deviceLocationFailureMessage(result.failure!))),
      );
      return;
    }
    final point = result.position!;
    _handleLocationPicked(point, formatCoordinates(point));
    widget.nearbyBeachesProvider?.pickLocation(point);
  }

  /// The short, non-blocking message [_handleUseMyLocation] shows for each
  /// [DeviceLocationFailure] reason — never a raw exception message.
  String _deviceLocationFailureMessage(DeviceLocationFailure failure) {
    switch (failure) {
      case DeviceLocationFailure.serviceDisabled:
        return 'Location services are turned off. Keeping your last location.';
      case DeviceLocationFailure.permissionDenied:
        return 'Location permission denied. Keeping your last location.';
      case DeviceLocationFailure.unavailable:
        return "Couldn't get your location right now. Keeping your last location.";
    }
  }

  /// Treats a beach tapped in `SearchScreen`'s results (#214) exactly like
  /// a map pick: selected location, name, data fetch and persistence all
  /// follow the same path as [_handleLocationPicked], plus it records
  /// [_selectedBeach] so the map highlights it and a compact info row
  /// shows its details without another tap. Unlike a map tap,
  /// `nearbyBeachesProvider.pickLocation` must be called explicitly here —
  /// this pick didn't come from `LocationMapCard`'s own tap handler, which
  /// is the thing that normally does that.
  void _handleBeachPicked(Beach beach) {
    final point = LatLng(beach.latitude, beach.longitude);
    // Invalidates any reverse-geocode lookup still in flight for whatever
    // was selected before (see [_placeNameRequestToken]) — a beach pick
    // always has a real name already, so there's nothing to resolve, but a
    // late-arriving result from the previous pick must not overwrite it.
    _placeNameRequestToken++;
    setState(() {
      _selectedLocation = point;
      _placeName = beach.name;
      _selectedBeach = beach;
    });
    unawaited(_fetchWeatherAndMarine(point));
    unawaited(_persistSelectedLocation(point, beach.name));
    widget.nearbyBeachesProvider?.pickLocation(point);
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.weatherProvider != widget.weatherProvider) {
      oldWidget.weatherProvider?.removeListener(_onProviderChanged);
      widget.weatherProvider?.addListener(_onProviderChanged);
    }
    if (oldWidget.marineProvider != widget.marineProvider) {
      oldWidget.marineProvider?.removeListener(_onProviderChanged);
      widget.marineProvider?.addListener(_onProviderChanged);
    }
    if (oldWidget.unitPreferencesProvider != widget.unitPreferencesProvider) {
      oldWidget.unitPreferencesProvider?.removeListener(_onProviderChanged);
      widget.unitPreferencesProvider?.addListener(_onProviderChanged);
    }
    if (oldWidget.nearbyBeachesProvider != widget.nearbyBeachesProvider) {
      oldWidget.nearbyBeachesProvider?.removeListener(_onProviderChanged);
      widget.nearbyBeachesProvider?.addListener(_onProviderChanged);
    }
    if (oldWidget.depthProvider != widget.depthProvider) {
      oldWidget.depthProvider?.removeListener(_onProviderChanged);
      widget.depthProvider?.addListener(_onProviderChanged);
    }
  }

  @override
  void dispose() {
    widget.marineProvider?.removeListener(_onProviderChanged);
    widget.weatherProvider?.removeListener(_onProviderChanged);
    widget.unitPreferencesProvider?.removeListener(_onProviderChanged);
    widget.nearbyBeachesProvider?.removeListener(_onProviderChanged);
    widget.depthProvider?.removeListener(_onProviderChanged);
    _sheetController.removeListener(_onSheetSizeChanged);
    // Only dispose a controller this screen created itself — disposing a
    // caller-supplied one (widget.sheetController, e.g. a widget test's own)
    // is that caller's job, the same pattern `LocationMapCard.mapController`
    // already follows.
    if (widget.sheetController == null) _sheetController.dispose();
    _mapController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Keeps [_sheetExpanded] in sync with [_sheetController]'s own fractional
  /// size, only flipping (and rebuilding) at [_sheetExpandThreshold] rather
  /// than on every drag frame.
  void _onSheetSizeChanged() {
    if (!_sheetController.isAttached || !mounted) return;
    final expanded = _sheetController.size > _sheetExpandThreshold;
    if (expanded != _sheetExpanded) setState(() => _sheetExpanded = expanded);
  }

  /// The floating +/- zoom buttons (issue #284) call this with
  /// [_mapController]; see [zoomMapBy] for the behavior.
  void _zoomBy(double delta) => zoomMapBy(_mapController, delta);

  /// The floating search field's own live geocoding (issue #284, replacing
  /// the former in-map-card search icon's expansion): drives
  /// [widget.placeSearchProvider] exactly as that expansion did.
  void _handleSearchChanged(String value) {
    setState(() => _searchQuery = value);
    widget.placeSearchProvider?.search(value);
  }

  /// Picks [place] exactly as a map tap would ([_handleLocationPicked]):
  /// recenters the map (via `_selectedLocation` flowing back into
  /// `LocationMapCard.center`) and reports the new point upward — but with
  /// the place's real looked-up name, never [formatCoordinates]'s fallback.
  /// Unlike a map tap or a beach pick, nothing else calls
  /// `nearbyBeachesProvider.pickLocation` for a place-search pick, so this
  /// does so explicitly, mirroring [_handleBeachPicked]/
  /// [_handleUseMyLocation]'s same explicit call for the same reason (the
  /// former in-map-card search icon used to do this itself, in
  /// `LocationMapCard._selectPlace`).
  void _selectSearchPlace(Place place) {
    final point = LatLng(place.latitude, place.longitude);
    setState(() => _searchQuery = '');
    _searchController.clear();
    widget.placeSearchProvider?.search('');
    widget.nearbyBeachesProvider?.pickLocation(point);
    _handleLocationPicked(point, place.name);
  }

  /// Kicks off (or skips, when nothing changed) [widget.depthProvider]'s
  /// fetch for [depthBeach] — the beach the water-depth tile/detail screen
  /// should show data for (see [build]'s own `depthBeach` local). Called
  /// once per [build] (after [_depthRequestedBeach] is compared against
  /// it), but the actual provider call is deferred to a post-frame
  /// callback: [DepthProvider.fetchForBeach] clears its `profile`
  /// synchronously and calls `notifyListeners()` before awaiting the
  /// network, and doing that *during* this screen's own build would
  /// trigger "setState()/markNeedsBuild() called during build" exactly
  /// like `initState`'s own deferred fetches above.
  void _maybeFetchDepthProfile(Beach? depthBeach) {
    final previouslyRequested = _depthRequestedBeach;
    final changed = depthBeach == null
        ? previouslyRequested != null
        : !isSameBeach(depthBeach, previouslyRequested);
    if (!changed) return;

    _depthRequestedBeach = depthBeach;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(widget.depthProvider?.fetchForBeach(depthBeach));
    });
  }

  /// Rebuilds whenever the (optional) [MarineProvider] or [WeatherProvider]
  /// notifies, so the loading/error states and the real weather values stay
  /// in sync with them.
  void _onProviderChanged() {
    if (mounted) setState(() {});
  }

  /// Re-triggers the marine and weather data fetches for [point]. A no-op
  /// for whichever provider wasn't supplied (matches the existing
  /// optional-provider pattern from the loading/error states above). Shared
  /// by the pull-to-refresh gesture ([_handleRefresh], re-fetching the
  /// current [_selectedLocation]) and a fresh map pick
  /// ([_handleLocationPicked], fetching the newly picked point).
  Future<void> _fetchWeatherAndMarine(LatLng point) async {
    await Future.wait([
      widget.marineProvider?.fetchData(point.latitude, point.longitude) ??
          Future.value(),
      widget.weatherProvider?.fetchData(point.latitude, point.longitude) ??
          Future.value(),
    ]);
  }

  /// Re-triggers the marine and weather data fetches for a pull-to-refresh
  /// gesture, for the currently selected location.
  Future<void> _handleRefresh() => _fetchWeatherAndMarine(_selectedLocation);

  /// Obtains a [FavoritesProvider] (async: it needs `SharedPreferences`)
  /// and pushes [SearchScreen] with it, so the favorite hearts and the
  /// favorites-only star toggle are live on the real navigation path.
  /// Tapping a beach result pops [SearchScreen] back with that [Beach]
  /// (#214), handled below exactly like a map pick; selecting a "Places"
  /// result instead calls [_handleLocationPicked] directly (via
  /// [SearchScreen.onLocationPicked]) while [SearchScreen] stays open.
  Future<void> _openSearch(BuildContext context) async {
    if (_openingSearch) return;
    _openingSearch = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!context.mounted) return;
      final pickedBeach = await Navigator.of(context).push<Beach>(
        MaterialPageRoute(
          builder: (context) => SearchScreen(
            favoritesProvider: FavoritesProvider(prefs),
            unitPreferencesProvider: widget.unitPreferencesProvider,
            nearbyBeachesProvider: widget.nearbyBeachesProvider,
            placeSearchProvider: widget.placeSearchProvider,
            onLocationPicked: _handleLocationPicked,
            onRefresh: widget.nearbyBeachesProvider == null
                ? null
                : () async => widget.nearbyBeachesProvider!.pickLocation(
                    _selectedLocation,
                  ),
          ),
        ),
      );
      if (pickedBeach != null) _handleBeachPicked(pickedBeach);
    } finally {
      _openingSearch = false;
    }
  }

  /// Issue #274: lets the user pick 2-3 of the currently fetched nearby
  /// beaches (favorites surfaced first, via a throwaway [FavoritesProvider]
  /// exactly like [_openSearch] builds one) and opens [CompareBeachesScreen]
  /// for them. With fewer than 2 nearby beaches fetched yet, there is
  /// nothing to compare -- a [SnackBar] says so rather than opening an
  /// empty/single-column screen.
  Future<void> _openCompareSelection(BuildContext context) async {
    if (_openingCompare) return;
    _openingCompare = true;
    try {
      final candidates = widget.nearbyBeachesProvider?.beaches ?? const [];
      if (candidates.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Not enough nearby beaches fetched yet to compare. Pick a '
              'map location with at least two nearby beaches first.',
            ),
          ),
        );
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      if (!context.mounted) return;
      final favoritesProvider = FavoritesProvider(prefs);
      final sorted = [
        ...favoritesProvider.favoritesAmong(candidates),
        ...candidates.where((beach) => !favoritesProvider.isFavorite(beach)),
      ];

      if (!context.mounted) return;
      final selected = await _showCompareSelectionSheet(
        context,
        sorted,
        favoritesProvider,
      );
      if (selected == null || selected.length < 2) return;
      if (!context.mounted) return;

      final nearbyBeachesProvider = widget.nearbyBeachesProvider;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => CompareBeachesScreen(
            beaches: selected,
            seaConditions: {
              for (final beach in selected)
                beach: nearbyBeachesProvider?.seaConditionFor(beach),
            },
            weatherRepository: widget.compareWeatherRepository,
            bathymetryService: widget.compareBathymetryService,
            unitPreferencesProvider: widget.unitPreferencesProvider,
          ),
        ),
      );
    } finally {
      _openingCompare = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final marineProvider = widget.marineProvider;
    // `NearbyBeachesProvider.beaches` is NOT sorted by distance anywhere
    // (Overpass returns elements in element-id order) - the nearest beach
    // must be found explicitly, by actual distance to _selectedLocation,
    // rather than assumed to be the first list entry. Null whenever there's
    // no provider or no beach was found, in which case SeaConditionsRow
    // falls back to its cardinal-only display.
    final nearestBeach = _nearestBeachTo(
      widget.nearbyBeachesProvider?.beaches ?? const [],
      _selectedLocation,
    );
    final seawardBearingDegrees = nearestBeach == null
        ? null
        : seawardBearingFromGeometry(nearestBeach);
    // #217: the water-depth tile keys off whichever beach the rest of Home
    // already treats as "the" selected beach for beach-specific data —
    // the one explicitly picked from Search when there is one, otherwise
    // the same nearest-fetched-beach the Sea section's shore-relation
    // above already uses. Triggering the actual fetch (deferred to a
    // post-frame callback) is handled separately so this stays a pure
    // computation, safe to run on every build.
    final depthBeach = _selectedBeach ?? nearestBeach;
    _maybeFetchDepthProfile(depthBeach);
    // Once data has loaded once, a pull-to-refresh re-fetch must not tear
    // down this screen (and the RefreshIndicator/scroll view driving that
    // very refresh) back to a full-screen shell — only the *first* load
    // (no data yet) uses the full-screen loading/error states below.
    final hasData = marineProvider?.currentData != null;
    // Only the very first load (nothing has ever rendered for this screen
    // instance) uses the full-screen shell below — once real content has
    // shown once, a later map pick re-fetching for a new location keeps
    // the header/map card on screen instead of hiding them again (#213);
    // see the sectional loading/error handling further down for that case.
    final isFirstLoad = !_hasLoadedOnce;
    if (hasData) _hasLoadedOnce = true;
    if (marineProvider != null &&
        marineProvider.isLoading &&
        !hasData &&
        isFirstLoad) {
      return _buildStatusShell(
        const Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation<Color>(_textPrimary),
          ),
        ),
      );
    }
    final error = marineProvider?.error;
    if (error != null && !hasData && isFirstLoad) {
      return _buildStatusShell(
        Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Unable to load marine data.\n$error',
              textAlign: TextAlign.center,
              style: const TextStyle(color: _textPrimary, fontSize: 15),
            ),
          ),
        ),
      );
    }
    final weatherProvider = widget.weatherProvider;
    final weatherData = weatherProvider?.currentData;
    // Drives the sectional loading placeholders below (hourly row, stat
    // grid): true only while a fetch is in flight for a location whose
    // data hasn't arrived yet — never while a same-location refresh keeps
    // showing the previous values (#213).
    final weatherLoading =
        weatherProvider != null &&
        weatherProvider.isLoading &&
        weatherData == null;
    // Same idea as [weatherLoading], for the Sea section below.
    final marineLoading =
        marineProvider != null && marineProvider.isLoading && !hasData;
    // A fetch for a freshly picked location that has failed, with nothing
    // to fall back to and nothing in flight — rendered inline in the Sea
    // section's place below (#228). The very first load's failure is
    // already handled by the full-screen error shell above (which returns
    // before this point), so in practice this only ever fires for a later
    // pick; computing it unconditionally (rather than gating on
    // `!isFirstLoad`) keeps it correct even if that earlier branch's
    // conditions ever change. Previously a later pick's marine error had
    // no visible rendering at all — the Sea section simply vanished next
    // to the new place name while the error was silently swallowed.
    final marineErrorMessage =
        marineProvider != null && !hasData && !marineLoading
        ? marineProvider.error
        : null;
    final unitSystem =
        widget.unitPreferencesProvider?.unitSystem ?? UnitSystem.metric;
    // The nearby-beaches search answered with no beach within its radius
    // (`kNearbyBeachesRadiusMeters`): this point is inland or far out at sea,
    // so BeachIQ shows no swim verdict and no sea values for it (weather is
    // still real, so the header and forecast stay). Not set while the search
    // is loading or failed -- only a definite "no beaches here".
    final farFromCoast =
        widget.nearbyBeachesProvider?.status == NearbyBeachesStatus.empty;
    final swimVerdict = farFromCoast
        ? const SwimVerdict(
            SwimSuitabilityLevel.unknown,
            'Far from the coast — pick a beach.',
          )
        : scoreSwimSuitability(
            waveHeightM: marineProvider?.currentData?.waveHeight,
            windSpeedKmh: weatherData?.windSpeed,
            rainChancePercent: weatherData?.rainChancePercent?.round(),
            weatherCode: weatherData?.weatherCode,
            airTemperatureC: weatherData?.temperature,
          );
    final effectiveNow = (widget.now ?? DateTime.now)();
    final hourly = _upcomingHourly(
      weatherData?.hourly ?? const [],
      effectiveNow,
    );
    // #215: a short status word + color per stat-grid metric, computed
    // once here (not per-tile) so the Wind speed/Rain chance/UV index
    // tiles and their detail screens can never disagree on the thresholds
    // behind "Calm"/"Moderate"/etc. — every classifier is reused as-is
    // from `swim_suitability.dart`'s own thresholds
    // (`wind_status.dart`/`rain_status.dart`) or from `uv_band.dart`.
    // Pressure has no defined status word (only a trend arrow), so its
    // tile omits the chip entirely, per the issue.
    final windStatus = windStatusFor(weatherData?.windSpeed);
    final rainStatus = rainChanceStatusFor(weatherData?.rainChancePercent);
    final uvIndex = weatherData?.uvIndex;
    final uvBand = uvIndex == null ? null : uvBandFor(uvIndex);
    // #217: the water-depth tile's own status word/color, from the #216
    // shallow-entry classification — null profile (not fetched/no
    // DepthProvider) and [ShallowEntrySteepness.unknown] (not enough data)
    // both fall back to "No data" below, never a fabricated reading.
    final depthProfile = widget.depthProvider?.profile;
    final depthClassification = depthProfile == null
        ? null
        : classifyShallowEntry(depthProfile);
    final depthValue = depthClassification == null
        ? _noData
        : formatShallowEntrySummary(depthClassification, unitSystem);
    final depthStatusLabel = depthClassification == null
        ? null
        : shallowEntryStatusLabel(depthClassification.steepness);
    final depthStatusColor = depthClassification == null
        ? null
        : shallowEntryStatusColor(depthClassification.steepness);
    // #251: the Sea/Current groups' marine-driven tiles (wave height, water
    // temp, current speed/direction, wave direction) all read from this one
    // `SeaCondition?` — null whenever nothing has been fetched yet (first
    // load) or a fetch failed with nothing to fall back to, in which case
    // every tile below falls back to its own "No data" via its null-safe
    // formatter, exactly like every other field in this grid.
    final seaCondition = farFromCoast ? null : marineProvider?.currentData;
    // Issue #273: the 7-14 day outlook, built from the weather/marine
    // repositories' already-fetched `daily` arrays (no extra request) —
    // `buildDailyOutlook` reuses `scoreSwimSuitability`'s exact thresholds
    // so a day's verdict never disagrees with today's suggestion pill.
    final dailyOutlook = buildDailyOutlook(
      weatherDaily: weatherData?.dailyForecast ?? const [],
      seaDaily: seaCondition?.dailyForecast ?? const [],
    );
    // The current-direction tile's own "status word" (issue #251's Current
    // group): the shore relation derived from the nearest beach's seaward
    // bearing, when both that bearing and a current-direction reading are
    // known. Null (never an invented relation) falls back to showing no
    // third line at all, matching the pre-#251 `SeaConditionsRow` behavior.
    final currentShoreRelation =
        seawardBearingDegrees == null || seaCondition?.currentDirection == null
        ? null
        : classifyDirection(
            degrees: seaCondition!.currentDirection!,
            convention: DirectionConvention.flowingToward,
            seawardBearingDegrees: seawardBearingDegrees,
          );
    // Issue #273: the sea hourly series capped to the next ~24 upcoming
    // entries, same reasoning as [_upcomingHourly] above — `forecast_days
    // =14` now makes the raw `hourly` list span up to 14 days, and
    // ForecastAlertList/the next-hour note are near-term-only features.
    final upcomingSeaHourly = _upcomingEntries<SeaHourly>(
      seaCondition?.hourly ?? const [],
      effectiveNow,
      (h) => h.time,
    );
    // #169/#229: upcoming heads-ups for the selected location, computed
    // fresh on every build from the same WeatherProvider/MarineProvider
    // hourly data the stat grid and Sea section already use — never a
    // hard-coded list. Restricted to the selected location's own daylight
    // (sunrise-sunset) windows when the API returned them; an empty
    // `daylightWindows` (missing from the response) leaves the list
    // unfiltered instead of dropping every alert. Both series are already
    // capped to the next ~24 hours ([hourly]/[upcomingSeaHourly]) so a
    // threshold crossing many days out (issue #273's wider `forecast_days`)
    // never reads as an "upcoming" heads-up.
    final forecastAlerts = buildForecastAlerts(
      weather: hourly,
      sea: upcomingSeaHourly,
      daylight: weatherData?.daylightWindows ?? const [],
      seawardBearingDegrees: seawardBearingDegrees,
      now: effectiveNow,
    );
    // #229: a single "what changes in the next hour" note, based on the
    // current time rather than daylight — still shown after sunset.
    final nextHourNote = buildNextHourNote(
      weather: hourly,
      sea: upcomingSeaHourly,
      seawardBearingDegrees: seawardBearingDegrees,
      now: effectiveNow,
    );

    // Issue #289: opens the Forecast screen with a snapshot of the
    // selected location's already-computed alerts/outlook — reachable
    // from both the next-hour note (when shown) and the dedicated entry
    // row in the expanded sheet.
    void openForecastScreen() {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/forecast'),
          builder: (context) => ForecastScreen(
            alerts: forecastAlerts,
            dailyOutlook: dailyOutlook,
            formatTemperature: (value) => _formatTemperature(value, unitSystem),
            now: widget.now,
          ),
        ),
      );
    }

    Widget buildGrabHandle() => Center(
      child: Container(
        key: const Key('sheet-grab-handle'),
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: _textSecondary.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );

    // The pre-#284 header row, unchanged content/logic (#253) — just moved
    // into the sheet.
    Widget buildHeader() => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _placeName,
                style: const TextStyle(
                  color: _textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 20,
                ),
              ),
              if (_headerSubtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  _headerSubtitle!,
                  style: const TextStyle(color: _textSecondary, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        Text(
          _formatTemperature(weatherData?.temperature, unitSystem),
          style: const TextStyle(
            color: _textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 44,
          ),
        ),
      ],
    );

    // The pre-#284 condition row (condition text + H/L), unchanged content —
    // not part of the mockup's collapsed sheet, so only shown expanded (see
    // docs/design.md's "Layout decision": "the list still describes each
    // element's content and behavior" for everything not explicitly named
    // in the collapsed sheet's own contents).
    Widget buildConditionRow() => Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          weatherData != null
              ? weatherCodeDescription(weatherData.weatherCode)
              : _noData,
          style: const TextStyle(color: _textSecondary, fontSize: 13),
        ),
        Text(
          'H:${_formatTemperature(weatherData?.highTemperature, unitSystem)} '
          'L:${_formatTemperature(weatherData?.lowTemperature, unitSystem)}',
          style: const TextStyle(color: _textSecondary, fontSize: 13),
        ),
      ],
    );

    Widget buildSwipeUpHint() => const Padding(
      padding: EdgeInsets.only(top: 4),
      child: Row(
        key: Key('sheet-swipe-up-hint'),
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.keyboard_arrow_up, size: 16, color: _textSecondary),
          SizedBox(width: 4),
          // `Flexible` (not a bare `Text`) so a narrow screen/large text
          // scale wraps this hint onto a second line instead of
          // overflowing — the Row itself is `mainAxisSize.max` (the
          // default) rather than `.min`, since `.min` would size to the
          // text's own unconstrained intrinsic width and overflow before
          // `Flexible` ever got a chance to shrink it.
          Flexible(
            child: Text(
              'swipe up for all details',
              textAlign: TextAlign.center,
              style: TextStyle(color: _textSecondary, fontSize: 12),
            ),
          ),
        ],
      ),
    );

    // Shared by both the collapsed and expanded sheet content — the
    // expanded body is this plus everything below it (Current/Air groups,
    // hourly row, 7-14 day outlook), per docs/design.md's "Layout decision":
    // "Expanded it shows the full Current, Air groups and the hourly
    // forecast as in the current Home screen."
    List<Widget> buildSheetTopContent({required bool expanded}) {
      return [
        buildGrabHandle(),
        buildHeader(),
        if (expanded) ...[const SizedBox(height: 12), buildConditionRow()],
        // #214: the beach picked in `SearchScreen`'s results is already
        // highlighted on the full-screen map behind this sheet
        // (`selectedBeach` flows into `LocationMapCard`); this is its
        // compact info row — only room for it once the sheet is expanded,
        // matching the mockup's collapsed state having no space for it.
        if (expanded && _selectedBeach != null) ...[
          const SizedBox(height: 16),
          _buildSelectedBeachInfo(
            _selectedBeach!,
            unitSystem,
            depthProfile: depthProfile,
            isDepthLoading: widget.depthProvider?.isLoading ?? false,
            onDepthTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.depth,
                hourly: const [],
                depthProfile: depthProfile,
                beach: depthBeach,
                currentWaveHeightMeters: seaCondition?.waveHeight,
                currentValue: seaCondition?.currentVelocity,
                currentDirectionValue: seaCondition?.currentDirection,
                seawardBearingDegrees: seawardBearingDegrees,
                unitSystem: unitSystem,
                measuredNearshoreDepth: _measuredDepthFor(depthBeach),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        SwimSuggestionPill(verdict: swimVerdict),
        // #289: Home shows at most one note — the next-hour note — never
        // the per-type daylight alert rows (moved to the Forecast screen).
        // Hidden entirely (no gap) when there is no next-hour note; never
        // replaced by a daylight alert when absent. Tapping it opens the
        // Forecast screen, same as the dedicated entry row below.
        if (nextHourNote != null) ...[
          const SizedBox(height: 16),
          GestureDetector(
            onTap: openForecastScreen,
            child: ForecastAlertList(
              alerts: const [],
              nextHourNote: nextHourNote,
              now: effectiveNow,
              wrap: true,
            ),
          ),
        ],
        // #213/#228: a fetch in flight for a new pick, or one that failed
        // outright, shows a loading/error note here instead of either the
        // previous pick's values or a silent blank gap — but (issue #251)
        // never hides the Sea group below it: each tile already falls back
        // to "No data" on its own null-safe formatter when there's nothing
        // to show yet.
        if (marineLoading) ...[
          const SizedBox(height: 20),
          _buildSectionLoading(height: _seaSectionPlaceholderHeight),
        ] else if (marineErrorMessage != null) ...[
          const SizedBox(height: 20),
          _buildSectionError(
            marineErrorMessage,
            height: _seaSectionPlaceholderHeight,
          ),
        ],
        const SizedBox(height: 20),
        StatTileGroup(
          label: 'Sea',
          icon: Icons.waves,
          tiles: [
            StatTile(
              key: const Key('wave-height-tile'),
              icon: Icons.waves,
              label: 'Wave height',
              value: _formatSeaWaveHeight(seaCondition?.waveHeight, unitSystem),
              onTap: () => Navigator.of(context).push(
                buildDetailRoute(
                  DetailMetric.waveHeight,
                  hourly: const [],
                  seaHourly: seaCondition?.hourly ?? const [],
                  currentValue: seaCondition?.waveHeight,
                  unitSystem: unitSystem,
                ),
              ),
            ),
            StatTile(
              key: const Key('water-temperature-tile'),
              icon: Icons.thermostat,
              label: 'Water temp',
              value: _formatSeaWaterTemperature(
                seaCondition?.seaSurfaceTemperature,
                unitSystem,
              ),
              onTap: () => Navigator.of(context).push(
                buildDetailRoute(
                  DetailMetric.waterTemperature,
                  hourly: const [],
                  seaHourly: seaCondition?.hourly ?? const [],
                  currentValue: seaCondition?.seaSurfaceTemperature,
                  unitSystem: unitSystem,
                ),
              ),
            ),
            StatTile(
              key: const Key('water-depth-tile'),
              icon: Icons.waves,
              label: 'Water depth',
              value: depthValue,
              statusLabel: depthStatusLabel,
              statusColor: depthStatusColor,
              onTap: () => Navigator.of(context).push(
                buildDetailRoute(
                  DetailMetric.depth,
                  hourly: const [],
                  depthProfile: depthProfile,
                  beach: depthBeach,
                  currentWaveHeightMeters: seaCondition?.waveHeight,
                  currentValue: seaCondition?.currentVelocity,
                  currentDirectionValue: seaCondition?.currentDirection,
                  seawardBearingDegrees: seawardBearingDegrees,
                  unitSystem: unitSystem,
                  measuredNearshoreDepth: _measuredDepthFor(depthBeach),
                ),
              ),
            ),
          ],
        ),
      ];
    }

    // Everything the expanded sheet adds on top of `buildSheetTopContent`:
    // the Current/Air groups, the hourly row and the 7-14 day outlook —
    // today's exact content/logic, just moved into the sheet.
    List<Widget> buildSheetExpandedExtras() => [
      const SizedBox(height: 20),
      _buildGroupDivider(),
      const SizedBox(height: 20),
      StatTileGroup(
        label: 'Current',
        icon: Icons.explore,
        tiles: [
          StatTile(
            key: const Key('current-speed-tile'),
            icon: Icons.speed,
            label: 'Current speed',
            value: _formatSeaCurrentSpeed(
              seaCondition?.currentVelocity,
              unitSystem,
            ),
            onTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.current,
                hourly: const [],
                seaHourly: seaCondition?.hourly ?? const [],
                currentValue: seaCondition?.currentVelocity,
                currentDirectionValue: seaCondition?.currentDirection,
                seawardBearingDegrees: seawardBearingDegrees,
                unitSystem: unitSystem,
              ),
            ),
          ),
          StatTile(
            key: const Key('current-direction-tile'),
            icon: Icons.navigation,
            iconRotationDegrees: seaCondition?.currentDirection,
            label: 'Current direction',
            value: _seaCurrentDirectionLabel(seaCondition?.currentDirection),
            statusLabel: currentShoreRelation == null
                ? null
                : _shoreRelationLabel(currentShoreRelation),
            statusColor: currentShoreRelation == null
                ? null
                : (currentShoreRelation == ShoreRelation.awayFromShore
                      ? _colorWarning
                      : _textSecondary),
            statusBold: currentShoreRelation == ShoreRelation.awayFromShore,
            onTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.current,
                hourly: const [],
                seaHourly: seaCondition?.hourly ?? const [],
                currentValue: seaCondition?.currentVelocity,
                currentDirectionValue: seaCondition?.currentDirection,
                seawardBearingDegrees: seawardBearingDegrees,
                unitSystem: unitSystem,
              ),
            ),
          ),
          StatTile(
            key: const Key('wave-direction-tile'),
            icon: Icons.navigation,
            iconRotationDegrees: seaCondition?.waveDirection == null
                ? null
                : seaCondition!.waveDirection! + 180,
            label: 'Wave direction',
            value: _seaWaveDirectionLabel(seaCondition?.waveDirection),
          ),
        ],
      ),
      const SizedBox(height: 20),
      _buildGroupDivider(),
      const SizedBox(height: 20),
      StatTileGroup(
        label: 'Air',
        icon: Icons.air,
        tiles: [
          StatTile(
            icon: Icons.air,
            label: 'Wind speed',
            value: _formatWindSpeedValue(weatherData?.windSpeed, unitSystem),
            unit: _windSpeedUnit(weatherData?.windSpeed, unitSystem),
            statusLabel: windStatus == null
                ? null
                : windStatusLabel(windStatus),
            statusColor: windStatus == null
                ? null
                : windStatusColor(windStatus),
            onTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.wind,
                hourly: weatherData?.hourly ?? const [],
                currentValue: weatherData?.windSpeed,
                unitSystem: unitSystem,
                now: widget.now,
              ),
            ),
          ),
          StatTile(
            icon: Icons.water_drop_outlined,
            label: 'Rain chance',
            value: _formatPercentValue(weatherData?.rainChancePercent),
            unit: _percentUnit(weatherData?.rainChancePercent),
            statusLabel: rainStatus == null
                ? null
                : rainChanceStatusLabel(rainStatus),
            statusColor: rainStatus == null
                ? null
                : rainChanceStatusColor(rainStatus),
            onTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.rainChance,
                hourly: weatherData?.hourly ?? const [],
                currentValue: weatherData?.rainChancePercent,
                now: widget.now,
              ),
            ),
          ),
          StatTile(
            icon: Icons.wb_sunny_outlined,
            label: 'UV index',
            value: _formatUvIndex(weatherData?.uvIndex),
            statusLabel: uvBand == null ? null : uvBandLabel(uvBand),
            statusColor: uvBand == null ? null : uvBandColor(uvBand),
            onTap: () => Navigator.of(context).push(
              buildDetailRoute(
                DetailMetric.uvIndex,
                hourly: weatherData?.hourly ?? const [],
                currentValue: weatherData?.uvIndex,
                now: widget.now,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 20),
      const Row(
        children: [
          Icon(Icons.access_time, size: 14, color: _textSecondary),
          SizedBox(width: 6),
          Text(
            'Hourly forecast',
            style: TextStyle(color: _textSecondary, fontSize: 13),
          ),
        ],
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: 90,
        child: weatherLoading
            ? _buildSectionLoading()
            : ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: hourly.length,
                separatorBuilder: (_, _) => const SizedBox(width: 20),
                itemBuilder: (context, index) {
                  final entry = hourly[index];
                  return HourlyForecastItem(
                    timeLabel: _hourLabel(entry.time, isFirst: index == 0),
                    icon: _iconForWeatherCode(entry.weatherCode),
                    temperature: _formatTemperature(
                      entry.temperature,
                      unitSystem,
                    ),
                    time: entry.time,
                    conditionDescription: weatherCodeDescription(
                      entry.weatherCode,
                    ),
                  );
                },
              ),
      ),
      const SizedBox(height: 20),
      InkWell(
        key: const Key('home-forecast-entry-row'),
        onTap: openForecastScreen,
        child: const Row(
          children: [
            Icon(Icons.calendar_month, size: 14, color: _textSecondary),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                'Forecast and 7-14 day outlook',
                style: TextStyle(color: _textSecondary, fontSize: 13),
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: _textSecondary),
          ],
        ),
      ),
    ];

    Widget buildSheetBody(ScrollController scrollController) {
      final children = buildSheetTopContent(expanded: _sheetExpanded);
      if (_sheetExpanded) {
        children.addAll(buildSheetExpandedExtras());
      } else {
        children.addAll([const SizedBox(height: 16), buildSwipeUpHint()]);
      }
      return DecoratedBox(
        decoration: const BoxDecoration(
          color: _bgGradientBottom,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: RefreshIndicator(
          onRefresh: _handleRefresh,
          child: SingleChildScrollView(
            key: const Key('home-sheet-scroll-view'),
            controller: scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [_bgBase, _bgGradientBottom],
              ),
            ),
          ),
          // The faint cloud texture from docs/design.md. Positioned ahead
          // of (i.e. visually under) the real content below, and
          // `IgnorePointer`/`RepaintBoundary`-wrapped by `CloudBackdrop`
          // itself, so it never intercepts taps on anything stacked above
          // it and never repaints while that content scrolls.
          const Positioned(top: 0, right: 0, child: CloudBackdrop()),
          SafeArea(
            child: Stack(
              children: [
                // Issue #284: the map now fills the whole screen behind
                // everything else, instead of a fixed 200dp card — see
                // docs/design.md's "Layout decision".
                Positioned.fill(
                  child: LocationMapCard(
                    edgeToEdge: true,
                    center: _selectedLocation,
                    placeName: _placeName,
                    tileProvider: widget.tileProvider,
                    nearbyBeachesProvider: widget.nearbyBeachesProvider,
                    onLocationPicked: _handleLocationPicked,
                    selectedBeach: _selectedBeach,
                    mapController: _mapController,
                  ),
                ),
                DraggableScrollableSheet(
                  controller: _sheetController,
                  initialChildSize: _sheetMinSize,
                  minChildSize: _sheetMinSize,
                  maxChildSize: _sheetMaxSize,
                  snap: true,
                  snapSizes: const [_sheetMinSize, _sheetMaxSize],
                  shouldCloseOnMinExtent: false,
                  builder: (context, scrollController) =>
                      buildSheetBody(scrollController),
                ),
                // The floating search field (#158's former in-map-card
                // search icon, now always visible rather than a toggle) and
                // its trailing overflow menu trigger — see
                // `_buildFloatingSearchField`.
                Positioned(
                  top: 16,
                  left: 16,
                  right: 16,
                  child: _buildFloatingSearchField(context),
                ),
                // The floating "my location"/zoom controls on the map's
                // right edge, per docs/design.md's "Layout decision".
                Positioned(
                  top: 84,
                  right: 16,
                  child: _buildMapControls(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The on-site measurement (issue #390) for [beach], if one exists.
  MeasuredNearshoreDepth? _measuredDepthFor(Beach? beach) => beach == null
      ? null
      : widget.measuredDepthRepository?.findFor(
          beach.latitude,
          beach.longitude,
        );

  /// The always-visible floating search field (issue #284, replacing #158's
  /// former in-map-card search icon toggle): [SearchField] wired to
  /// [widget.placeSearchProvider] exactly as that expansion was, plus a
  /// trailing overflow button opening the same [_showMapOverflowMenu] the
  /// old docked location bar's "..." button used to (there is no docked bar
  /// left for it to live in).
  Widget _buildFloatingSearchField(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SearchField(
                key: const Key('home-search-field'),
                controller: _searchController,
                onChanged: _handleSearchChanged,
                hintText: 'Search city or beach',
              ),
            ),
            const SizedBox(width: 8),
            _FloatingCircleButton(
              key: const Key('home-search-overflow'),
              icon: Icons.more_horiz,
              tooltip: 'More',
              onPressed: () => _showMapOverflowMenu(
                context,
                onBeaches: () => _openSearch(context),
                onUseMyLocation: widget.deviceLocationService == null
                    ? null
                    : () => unawaited(_handleUseMyLocation(context)),
                unitPreferencesProvider: widget.unitPreferencesProvider,
                conditionAlertDispatcher: widget.conditionAlertDispatcher,
                onCompare: () => unawaited(_openCompareSelection(context)),
              ),
            ),
          ],
        ),
        _buildSearchResults(),
      ],
    );
  }

  /// The floating search field's own live geocoding results panel — loading/
  /// empty/error/loaded, the same states the former in-map-card search icon
  /// expansion (`LocationMapCard._buildPlaceResults`) showed, moved here
  /// now that the field itself lives on `HomeScreen`.
  Widget _buildSearchResults() {
    final provider = widget.placeSearchProvider;
    if (provider == null) return const SizedBox.shrink();

    return AnimatedBuilder(
      animation: provider,
      builder: (context, _) {
        if (_searchQuery.trim().isEmpty) return const SizedBox.shrink();

        Widget content;
        switch (provider.status) {
          case PlaceSearchStatus.idle:
            return const SizedBox.shrink();
          case PlaceSearchStatus.loading:
            content = const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          case PlaceSearchStatus.error:
            content = Text(
              provider.error ?? 'Could not search for places.',
              style: const TextStyle(color: _mapTextOnPaper, fontSize: 13),
            );
          case PlaceSearchStatus.empty:
            content = Text(
              'No places match "${_searchQuery.trim()}".',
              style: const TextStyle(color: _textSecondary, fontSize: 13),
            );
          case PlaceSearchStatus.loaded:
            content = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < provider.results.length; i++)
                  _buildSearchResultRow(i, provider.results[i]),
              ],
            );
        }

        return Container(
          key: const Key('home-search-results'),
          width: double.infinity,
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: content,
        );
      },
    );
  }

  /// One row of the loaded search results, keyed by [index] rather than the
  /// place's name alone — geocoding results routinely share a name (e.g.
  /// two different "Paris"es), and a name-only key would collide and trip
  /// Flutter's duplicate-key assertion, the same reasoning
  /// `location_map_card.dart`'s own (pre-#284) search-result rows and
  /// `search_screen.dart`'s "Places" rows document.
  Widget _buildSearchResultRow(int index, Place place) {
    final subtitleParts = [
      if (place.admin1 != null) place.admin1!,
      if (place.country != null) place.country!,
    ];
    final subtitle = subtitleParts.isEmpty ? null : subtitleParts.join(', ');

    return InkWell(
      key: ValueKey('home-search-result-$index-${place.name}'),
      onTap: () => _selectSearchPlace(place),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            const Icon(Icons.place_outlined, size: 18, color: _mapTextOnPaper),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    place.name,
                    style: const TextStyle(
                      color: _mapTextOnPaper,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: _textSecondary,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The floating "my location"/+/- zoom buttons on the map's right edge,
  /// per docs/design.md's "Layout decision". The "my location" button is
  /// hidden entirely when [widget.deviceLocationService] is null, the same
  /// optional pattern the overflow menu's own "Use my location" entry
  /// already follows (issue #254) — this is just a second, always-visible
  /// entry point to the same [_handleUseMyLocation] flow.
  Widget _buildMapControls(BuildContext context) {
    return Column(
      children: [
        if (widget.deviceLocationService != null) ...[
          _FloatingCircleButton(
            key: const Key('home-my-location-button'),
            icon: Icons.my_location,
            tooltip: 'Use my location',
            onPressed: () => unawaited(_handleUseMyLocation(context)),
          ),
          const SizedBox(height: 12),
        ],
        _FloatingCircleButton(
          key: const Key('home-zoom-in-button'),
          icon: Icons.add,
          tooltip: 'Zoom in',
          onPressed: () => _zoomBy(1),
        ),
        const SizedBox(height: 12),
        _FloatingCircleButton(
          key: const Key('home-zoom-out-button'),
          icon: Icons.remove,
          tooltip: 'Zoom out',
          onPressed: () => _zoomBy(-1),
        ),
      ],
    );
  }

  /// The compact info row for [beach] shown under the map card once it has
  /// been picked from `SearchScreen`'s results (#214) — the same fields
  /// (price, wave height, water temperature, shoes advice, parking, beach
  /// club, cafe) `BeachResultCard` already renders for a search result, so
  /// this reuses that widget rather than duplicating its formatting.
  ///
  /// [_handleBeachPicked] also re-fetches nearby beaches for [beach]'s own
  /// location, which replaces [NearbyBeachesProvider.beaches] (and its
  /// `seaConditionFor` lookup, keyed by instance) with fresh [Beach]
  /// instances — so [beach] itself (handed down from `SearchScreen`,
  /// before that re-fetch) would never match and always render "No data"
  /// once it resolves. [isSameBeach] resolves the live instance for that
  /// lookup instead, the same value-based matching `LocationMapCard` uses
  /// for its highlight.
  Widget _buildSelectedBeachInfo(
    Beach beach,
    UnitSystem unitSystem, {
    required DepthProfile? depthProfile,
    required bool isDepthLoading,
    required VoidCallback onDepthTap,
  }) {
    final liveBeach = (widget.nearbyBeachesProvider?.beaches ?? const [])
        .firstWhere((b) => isSameBeach(b, beach), orElse: () => beach);
    final seaCondition = widget.nearbyBeachesProvider?.seaConditionFor(
      liveBeach,
    );
    return BeachResultCard(
      placeName: liveBeach.name,
      areaSubtitle: liveBeach.city,
      temperature: _formatTemperature(
        widget.weatherProvider?.currentData?.temperature,
        unitSystem,
      ),
      fee: liveBeach.fee,
      waveHeightMeters: seaCondition?.waveHeight,
      waterTemperatureCelsius: seaCondition?.seaSurfaceTemperature,
      shoeAdvice: adviseOnShoes(liveBeach.surface),
      surface: parseBeachSurface(liveBeach.surface),
      hasParking: liveBeach.hasParking,
      hasBeachResort: liveBeach.hasBeachResort,
      hasCafe: liveBeach.hasCafe,
      unitSystem: unitSystem,
      borderRadius: BorderRadius.circular(24),
      // #257: a one/two-line water-depth / non-swimmer summary, shown only
      // here -- SearchScreen's result list never fetches a depth profile
      // per result, so it never passes these and renders exactly as
      // before.
      showDepthSummary: true,
      isDepthLoading: isDepthLoading,
      depthProfile: depthProfile,
      onDepthTap: onDepthTap,
    );
  }

  /// A thin divider line between two of the stat grid's groups (issue
  /// #251's "Sea"/"Current"/"Air" groups) — low-opacity `text.secondary` so
  /// it reads as a subtle separator, matching the grid's own "no hard
  /// borders" direction (docs/design.md).
  Widget _buildGroupDivider() {
    return Divider(color: _textSecondary.withValues(alpha: 0.15), height: 1);
  }

  /// The same spinner [_buildStatusShell] uses for the full-screen loading
  /// state, reused inline (#213) for a single section (the Sea row, the
  /// stat grid or the hourly row) while its own data is loading for a
  /// newly picked location — rather than the whole screen being replaced.
  /// [height] bounds it to that section's usual footprint; null lets it
  /// fill whatever space its parent already constrains (e.g. the hourly
  /// row's own fixed-height `SizedBox`).
  Widget _buildSectionLoading({double? height}) {
    const spinner = Center(
      child: CircularProgressIndicator(
        strokeWidth: 2,
        valueColor: AlwaysStoppedAnimation<Color>(_textPrimary),
      ),
    );
    return height == null ? spinner : SizedBox(height: height, child: spinner);
  }

  /// Shown in the Sea section's place when a fetch for the newly picked
  /// location has failed and there's no previous data to fall back to
  /// (#228) — the sectional counterpart to the full-screen error state
  /// [build] uses for the very first load, so a later pick's failure is
  /// never silently left blank. Mirrors that state's wording; [height]
  /// bounds it to the Sea section's usual footprint, matching
  /// [_buildSectionLoading].
  Widget _buildSectionError(String error, {double? height}) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: _colorWarning, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Unable to load marine data.\n$error',
              style: const TextStyle(color: _textPrimary, fontSize: 13),
              // Bounded (rather than unbounded) only when [height] also
              // bounds the box around this text, so a long error is
              // truncated with an ellipsis rather than wrapping onto a
              // third line. Known limitation: at 1.0 text scale this still
              // fits the fixed height below; at a large system text scale
              // two lines can themselves exceed it, and `Center` neither
              // clips nor throws, so the text would paint past the box
              // rather than being cut off — capping the line count narrows
              // that gap but doesn't close it.
              maxLines: height == null ? null : 2,
              overflow: height == null ? null : TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    return height == null
        ? content
        : SizedBox(
            height: height,
            child: Center(child: content),
          );
  }

  /// Wraps [child] in the same background/[SafeArea]/cloud-backdrop shell
  /// as the loaded layout (see [build]), for the loading and error states.
  Widget _buildStatusShell(Widget child) {
    return Scaffold(
      body: Stack(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [_bgBase, _bgGradientBottom],
              ),
            ),
          ),
          const Positioned(top: 0, right: 0, child: CloudBackdrop()),
          SafeArea(child: child),
        ],
      ),
    );
  }
}

/// A small circular white floating button, issue #284's shared look for the
/// map-first layout's "my location"/+/- zoom buttons and the floating
/// search field's trailing overflow trigger — [Material] (not a plain
/// `IconButton`) so it gets a real elevation/shadow against the map behind
/// it, matching the mockup's floating circles.
class _FloatingCircleButton extends StatelessWidget {
  const _FloatingCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  static const _iconColor = Color(0xFF2E3057);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 3,
      child: IconButton(
        icon: Icon(icon, color: _iconColor),
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }
}
