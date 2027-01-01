# Architecture

BeachIQ is a Flutter app (SDK `^3.8.1`). Both screens from `docs/design.md` are now
implemented and wired to real data: the Home screen is a map-first live weather/
sea-conditions/swim-suitability dashboard for a user-selected location (tapped on the
map, searched by place name, or restored from a previous session) — a full-screen
interactive map (beach outlines, amenity markers, a floating search field) behind a
draggable bottom sheet holding the location's details, a dedicated Forecast screen for
the full alert list and 7-14 day outlook, and a detail screen for every stat tile — and
the Search screen shows real nearby beaches (from OpenStreetMap) and real place-name
search results, enriched with marine data, favorites and unit preferences.

## Layers

### `lib/data/models`

Plain Dart data classes:

- `Beach` (`lib/data/models/beach.dart`) — `name`, `city`, `latitude`, `longitude`,
  plus OSM-derived fields: `surface`, `hasLifeguard`, `fee` (`BeachFee`: `free`/`paid`/
  `unknown`), the amenity flags `hasShower`/`hasToilets`/`hasChangingRoom`/
  `hasParking`/`hasCafe`/`hasBeachResort`, an optional `geometry` (polygon/line
  points), and `amenities` (a `List<BeachAmenity>` — the same amenities as the boolean
  flags, but with their own real map position each).
- `BeachAmenity` (`lib/data/models/beach_amenity.dart`) — a single real-world amenity
  (`AmenityKind`: `toilets`/`shower`/`changingRoom`/`parking`/`cafe`/`beachResort`/
  `lifeguard`) with its OSM position and optional `name`. Unlike `Beach`'s boolean
  `has...` flags (which only say "at least one of this kind exists nearby"), this
  carries where each one actually is, for the map's amenity markers.
- `Place` (`lib/data/models/place.dart`) — a geocoding search result: `name`, optional
  `admin1`/`country`, `latitude`, `longitude`. `Place.tryFromJson` returns `null`
  (rather than throwing) for an entry missing a required field, so one malformed
  result doesn't fail a whole search.
- `SeaCondition` (`lib/data/models/sea_condition.dart`) — `waveHeight`, `waveDirection`,
  `wavePeriod`, `seaSurfaceTemperature`, `currentVelocity` (ocean current speed in
  km/h — Open-Meteo's `ocean_current_velocity` needs no unit conversion, see the
  field's doc comment for how this was verified), `currentDirection` (degrees,
  oceanographic "flowing toward" convention — the opposite of `waveDirection`'s
  meteorological "coming from" convention), and `hourly` (a `List<SeaHourly>`, the
  same five fields per hour), parsed from the Open-Meteo Marine API's `current`/
  `hourly` objects. Every field but a `SeaHourly`'s `time` is nullable, so "no data"
  is never confused with a real zero.
- `WeatherCondition` (`lib/data/models/weather_condition.dart`) — `temperature`,
  `windSpeed`, `weatherCode`, plus `pressureHpa`, `uvIndex`, `rainChancePercent`,
  `highTemperature`/`lowTemperature`, `daylightWindows` (#229: a `List<DaylightWindow>`
  — one `sunrise`/`sunset` pair per forecast day, from `daily.sunrise`/`daily.sunset`;
  a day missing either value is dropped rather than paired with a fabricated one) and
  a list of `WeatherHourly` entries (`time`, `temperature`, `weatherCode`, plus
  nullable `windSpeed`, `windGusts`, `cloudCoverPercent`, `rainChancePercent`,
  `pressureHpa`), parsed from Open-Meteo's `current`/`hourly`/`daily` fields. Missing
  values stay `null` rather than being fabricated as zero.
- `WeatherCode` (`lib/data/models/weather_code.dart`) — maps Open-Meteo's numeric WMO
  weather code to a human-readable description (`weatherCodeDescription`).
- `DepthSample`/`DepthProfile` (`lib/data/models/depth_profile.dart`) — a nearshore
  depth-profile sample (distance from shore + depth, `depthMeters` nullable for
  land/NoData, never `0`) and the profile itself (an ordered list of samples,
  `available`, and `approximate` — always `true`, since the underlying EMODnet grid is
  coarse). `DepthProfile.unavailable()` is the single "nothing to show" result every
  failure path in `BathymetryService`/`DepthCache` returns. Built for the water-depth
  tile (#217) from the data layer `BathymetryService` fetches (#216).
- `MeasuredNearshoreDepth`/`MeasuredDepthPoint`
  (`lib/data/models/measured_nearshore_depth.dart`) — issue #390's real, on-site depth
  readings for the first ~10 m from the water's edge, the only *certain* source of
  nearshore depth the app has (EMODnet's grid is too coarse for that range). One entry
  per measured beach: `latitude`/`longitude` + `radiusMeters` for matching, `measuredOn`/
  `measuredBy`/`method`/`reference`/an optional `note`, and an ordered list of
  `MeasuredDepthPoint`s (`distanceMeters` + `depthCm`). `tryParse` drops (returns `null`
  for) any entry with a missing field, an out-of-range number, or unordered/empty
  readings rather than showing a wrong depth.

### `lib/data/mappers`

- `mapOverpassToBeaches` (`lib/data/mappers/osm_beach_mapper.dart`) — turns a raw
  Overpass JSON response into `Beach` objects: groups `natural=beach` ways/nodes,
  merges adjoining ways that represent the same physical beach (union-find over a 30m
  distance threshold), and attaches nearby amenity elements (showers, toilets,
  changing rooms, parking, cafés, lifeguards, beach resorts) — both as a boolean flag
  and as a `BeachAmenity` with its real position — to the nearest beach within 150m.

### `lib/data/static_beaches.dart`

A hardcoded `List<Beach>` of 10 Turkish beaches. Used as the Search screen's
placeholder data when no `NearbyBeachesProvider` is supplied, and as `BeachCache`'s
offline fallback (filtered to a radius) when a live Overpass fetch fails and nothing
is cached yet.

### `lib/data/selected_location_prefs_keys.dart`

`SharedPreferences` key constants (`selectedLocationLatPrefsKey`/
`selectedLocationLonPrefsKey`/`selectedLocationNamePrefsKey`) for the Home screen's
persisted selected location. Promoted out of `home_screen.dart` (where they used to
be private) so `lib/logic/background_alert_task.dart` (#359) can read the same
persisted location without duplicating the string literals.

### `lib/data/services`

- `MarineApiService` (`lib/data/services/api_service.dart`) — single-location
  Open-Meteo Marine API call (`wave_height,sea_surface_temperature,wave_period,
  wave_direction,ocean_current_velocity,ocean_current_direction`, plus their hourly
  equivalents), used by `MarineRepository`/`MarineProvider` for the Home screen.
- `WeatherApiService` (`lib/data/services/weather_api_service.dart`) — calls the
  Open-Meteo Forecast API for `current` (`temperature_2m,wind_speed_10m,weather_code`),
  `hourly` (`temperature_2m,weather_code,uv_index,precipitation_probability,
  pressure_msl,wind_speed_10m,wind_gusts_10m,cloud_cover`) and `daily`
  (`temperature_2m_max,temperature_2m_min`) fields.
- `MarineBatchService` (`lib/data/services/marine_batch_service.dart`) — fetches wave
  height and sea surface temperature for many beach coordinates in a single
  multi-location Open-Meteo Marine request (comma-separated `latitude`/`longitude`),
  with a 1-hour in-memory cache keyed by the sorted coordinate list. Used by
  `NearbyBeachesProvider` instead of `MarineApiService`.
- `GeocodingService` (`lib/data/services/geocoding_service.dart`) — calls the free,
  keyless Open-Meteo Geocoding API (`geocoding-api.open-meteo.com/v1/search`) to look
  up places by name. A query shorter than 2 characters short-circuits to `[]` with no
  request. Used by `PlaceSearchProvider`.
- `buildNearbyBeachesQuery` (`lib/data/services/overpass_query_builder.dart`) — a pure
  function building the Overpass QL query for beaches (`natural=beach`, full geometry)
  and nearby amenities within `radiusMeters` (default 20000) of a point.
- `OverpassService` (`lib/data/services/overpass_service.dart`) — executes an Overpass
  QL query against the public Overpass API. Four public mirrors (`defaultEndpoints`)
  are tried with **hedged** requests: the first starts immediately, each next one
  starts as soon as the previous fails or after a 4s `hedgeDelay`, and the first
  successful answer wins (the public servers are often overloaded or unreachable from
  some networks, so waiting for one at a time could take minutes); the whole call
  gives up after a 40s `overallTimeout`. HTTP 429/504 responses and request timeouts
  are retried per-endpoint with a bounded exponential backoff before moving to the
  next mirror; concurrent calls for the exact same query string are de-duplicated so
  only one HTTP request is made.
- `NotificationService`/`LocalNotificationsPlugin` (`lib/data/services/notification_service.dart`)
  — initializes `flutter_local_notifications`, requests the platform's runtime
  notification permission once, and shows a single foreground "conditions turned
  favorable" notification. `LocalNotificationsPlugin` is the injectable interface
  (`RealLocalNotificationsPlugin` in production) so tests never touch a real platform
  channel. A no-op if the permission was denied. Used by `ConditionAlertDispatcher`.
- `DeviceLocationService`/`DeviceLocationSource` (`lib/data/services/device_location_service.dart`)
  — issue #254's opt-in device-location lookup, backing the Home screen's overflow
  menu's "Use my location" action. `DeviceLocationSource` is the injectable interface
  (`GeolocatorDeviceLocationSource` in production, wrapping the `geolocator` plugin's
  static methods) so tests never touch real GPS hardware or a real permission dialog.
  `getCurrentLocation` checks location services are on, checks (and, only then, once,
  in direct response to the caller's own request) requests permission, then reads a
  `LocationAccuracy.low` (city-level) fix — paired with Android's manifest declaring
  only `ACCESS_COARSE_LOCATION` (no fine, no background location) and iOS's
  `NSLocationWhenInUseUsageDescription`. Every failure (services off, permission
  denied, or any other platform error) resolves to a `DeviceLocationResult.failure`
  with a `DeviceLocationFailure` reason, never a thrown exception and never a
  fabricated position.
- `ReverseGeocodingService`/`PlacemarkLookup` (`lib/data/services/reverse_geocoding_service.dart`)
  — issue #254's reverse-geocoding lookup, turning a device-location or map-tap pick's
  coordinates into a short display name (e.g. "Çeşme, İzmir", via `displayNameFromPlacemark`:
  locality or sub-administrative area, plus region when it adds information). 
  `PlacemarkLookup` is the injectable interface (`GeocodingPlacemarkLookup` in
  production, wrapping the `geocoding` plugin's `Geocoding.placemarkFromCoordinates`)
  so tests never touch a real platform geocoder channel. Results are cached by
  `ReverseGeocodeCache` (below) so the same area is never looked up twice. Any failure
  (a `PlatformException` — rate limiting, no Google Play Services — an empty result, or
  a placemark with no usable name) resolves to `null`, never a made-up name; `HomeScreen`
  falls back to `location_map_card.dart`'s `formatCoordinates` in that case. The
  `geocoding` plugin has no web implementation, so the module's top-level
  `buildReverseGeocodingService({bool isWeb = kIsWeb, required prefs})` factory (used by
  `main()` instead of calling the constructor directly) returns `null` on web rather than
  constructing `GeocodingPlacemarkLookup()` there, which would otherwise throw
  synchronously and crash the app before its first frame.
- `BathymetryService` (`lib/data/services/bathymetry_service.dart`) — fetches a beach's
  nearshore depth profile (#216) from EMODnet Bathymetry's public WMS `GetFeatureInfo`
  endpoint (`ows.emodnet-bathymetry.eu/wms`, the `emodnet:mean` layer, no API
  key): one small request per point on the beach's seaward transect (see
  `lib/logic/transect.dart`), up to 5 per beach. Tolerantly parses either a JSON or
  GeoServer plain-text response body and never throws — any failure (no geometry/
  bearing to build a transect from, network error, timeout, non-200, an unparseable
  body, or every point landing on land/NoData) resolves to `DepthProfile.unavailable()`.
- `MeasuredDepthRepository` (`lib/data/services/measured_depth_repository.dart`) —
  issue #390: loads and parses the bundled `assets/measured_depths.json` (format and
  measuring guide: `docs/measured-depth.md`) into `MeasuredNearshoreDepth` entries via
  `MeasuredNearshoreDepth.tryParse`. `load()` never throws — a missing, unreadable or
  malformed file yields `MeasuredDepthRepository.empty()`. `findFor(lat, lon)` returns
  the closest entry whose own `radiusMeters` contains that position, or `null`.

### `lib/data/repositories`

- `MarineRepository` (`lib/data/repositories/marine_repository.dart`) — wraps
  `MarineApiService`, turns the response's `current`/`hourly` objects into a
  `SeaCondition`. Throws a descriptive exception if `current` is missing or
  malformed.
- `WeatherRepository` (`lib/data/repositories/weather_repository.dart`) — wraps
  `WeatherApiService`, turns the response into a `WeatherCondition`. Same error
  handling shape as `MarineRepository`.
- `BeachRepository` (`lib/data/repositories/beach_repository.dart`) — returns
  `staticBeaches` from `getBeaches()`. Not used by either screen directly any more
  (Search gets its real list from `NearbyBeachesProvider`, falling back to
  `staticBeaches` itself when no provider is supplied); kept as a stable interface.

### `lib/data/services/beach_cache.dart`

`BeachCache` — a persistent (`SharedPreferences`-backed) cache of OSM beach query
results, keyed by a coarse grid cell (`gridSize` degrees, default 0.25°) so nearby
picks share a cache entry. Each entry has a 7-day TTL; an expired entry is still
returned immediately (stale-while-revalidate) with `isStale: true`, letting the caller
trigger a background `refresh()`. When nothing is cached and the live fetch fails,
falls back to `staticBeaches` filtered to `fallbackRadiusKm` (default 100km) and marks
the result `isFallback: true`.

### `lib/data/services/depth_cache.dart`

`DepthCache` — a persistent (`SharedPreferences`-backed) cache of `DepthProfile`s (#216),
keyed by a coarse grid cell (`gridSize` degrees, default 0.001°, close to EMODnet's own
~115m cells) with a 90-day TTL — mirroring `BeachCache`'s pattern, with one difference:
an expired entry is simply treated as a miss and re-fetched, there is no
stale-while-revalidate step. Only an `available` profile is cached, so a transient
failure is retried on the next call rather than remembered for 90 days.

### `lib/data/services/reverse_geocode_cache.dart`

`ReverseGeocodeCache` — a persistent (`SharedPreferences`-backed) cache of
reverse-geocoded display names (#254), keyed by a coarse grid cell (`gridSize`
degrees, default 0.01°, ~1.1km) with a 30-day TTL — mirroring `DepthCache`'s "an
expired entry is simply treated as a miss and re-fetched" pattern. Only a non-empty
name is cached, so a failed lookup is retried on the next call rather than remembered.

### `lib/logic`

Pure, platform-agnostic logic with no I/O:

- `scoreSwimSuitability` (`lib/logic/swim_suitability.dart`) — scores wave height, wind
  speed, rain chance and the current weather code/air temperature (each optional) into
  a `SwimVerdict` (`good`/`caution`/`poor`/`unknown`) with a one-line message, used by
  the Home screen's suggestion pill. `unknown` only when every input is missing.
  Thunderstorms/snow/freezing rain score `poor`; rain/drizzle/showers and fog score
  `caution`; an overcast sky (WMO code 3) scores `caution` only when the air is below
  `overcastCoolAirTemperatureC` (22°C). `good` additionally requires a known wave
  height — calm wind and dry weather alone can't claim "good" when the sea state is
  unknown, capping at `unknown` ("No sea data — check local flags.") instead. Also
  defines the moderate/high thresholds (`moderateWindSpeedKmh`, `highWaveHeightM`,
  etc.) that `forecast_alerts.dart` reuses so the two never disagree about what
  "windy" or "rough" means.
- `windStatusFor`/`windStatusLabel`/`windStatusColor` (`lib/logic/wind_status.dart`) and
  `rainChanceStatusFor`/`rainChanceStatusLabel`/`rainChanceStatusColor`
  (`lib/logic/rain_status.dart`) — classify a wind speed or rain chance into a
  calm/moderate/strong (or low/medium/high) status word + color for the Home stat
  grid's tiles (#215), reusing `swim_suitability.dart`'s exact moderate/high thresholds
  so a tile's status word can never disagree with the suggestion pill's verdict.
- `ConditionAlertService` (`lib/logic/condition_alert_service.dart`) — decides whether
  a "conditions turned favorable" alert should fire on a verdict transition (only on
  not-good → good). Pure trigger-decision logic; `ConditionAlertDispatcher` (see
  `lib/logic/providers`) is the delivery half that actually calls it.
- `buildForecastAlerts` (`lib/logic/forecast_alerts.dart`) — a pure function producing
  `ForecastAlert`s (wind/waves/clouds/rain/current) from hourly weather and sea data:
  a rule fires on a fast rise (wind, waves, current) within a 2-hour window or on
  crossing a moderate/high threshold (wind, waves, rain — reusing
  `swim_suitability.dart`'s thresholds), or on the weather code moving from
  clear/partly-cloudy into overcast/rain/snow/thunderstorm (clouds) — snow is the
  exact WMO snow codes (71/73/75/77/85/86), deliberately narrower than
  `home_screen.dart`'s icon grouping, which also sweeps in two WMO-undefined codes
  as a decorative fallback. Adjacent triggered
  hours are merged into one alert window. The current rule only covers "speed rises"
  — the owner's "current turns away from shore" half needs
  `wave_shore_relation.dart`'s classifier plus a beach's shore bearing, not wired up
  here. Takes an optional `daylight` (`List<DaylightWindow>`, #229): when non-empty,
  drops any alert whose window isn't entirely inside one of the location's
  sunrise-sunset pairs; empty (the API returned none) leaves the list unfiltered.
  `buildNextHourNote` (#229) is a sibling pure function: a single heads-up comparing
  only the current hour to the next one with the same rules/thresholds, never
  daylight-filtered (so it can still show after sunset), suppressed when the hourly
  entry anchoring "now" is more than an hour stale. Both are rendered on the Home
  screen by `ForecastAlertList` (see `lib/presentation/widgets`). Issue #252: every
  `ForecastAlert.message` (and `buildNextHourNote`'s own message) is day-prefixed
  ("tomorrow ...", or the full weekday name beyond that, "yesterday " for a
  pre-trigger baseline hour on the day before `now`) whenever its window isn't on
  `now`'s calendar day — otherwise an evening session's only-remaining window (after
  today's sunset) would read as a bare, already-past-looking hour. The day/calendar
  comparison is done on UTC year/month/day fields rather than a `Duration`, so it
  stays correct across a daylight-saving transition.
- `classifyPressureTrend` (`lib/logic/pressure_trend.dart`) — classifies a pressure
  reading as `rising`/`steady`/`falling` against an earlier one (>= 1 hPa change
  either way is a trend, matching the ~1 hPa/3h "rapid change" meteorological
  convention), with `pressureTrendLabel`/`pressureTrendExplanation` for the Pressure
  detail screen's copy. `null` ("not enough data") is distinct from `steady`.
- `seawardBearingFromGeometry`/`classifyDirection`
  (`lib/logic/wave_shore_relation.dart`) — derives a beach's seaward-pointing bearing
  from its OSM geometry and amenities (a heuristic: land-side amenities are assumed to
  cluster away from the water, so "away from the amenities' average position, toward
  the geometry centroid" approximates the seaward direction — see the function's doc
  comment for its limitations), then classifies a current's or wave's direction of
  travel as `towardShore`/`awayFromShore`/`alongShore` relative to it (within 45° of
  the seaward/landward normal counts as away/toward; the rest is along-shore). Used by
  the Home screen's Sea section and the Ocean Current detail screen to flag a current
  or wave heading out to sea.
- `transectPoints`/`seawardTransectFor` (`lib/logic/transect.dart`) — pure geometry
  (built on `latlong2`'s `Distance.offset`) computing points running out from a start
  coordinate along a bearing. `seawardTransectFor(Beach)` builds a beach's nearshore
  depth transect (#216): its OSM geometry's centroid, out along
  `seawardBearingFromGeometry`, at `defaultTransectDistancesMeters` (0/100/200/300/400
  m). Returns `null` — never a guessed direction — when the beach has no geometry or
  no derivable seaward bearing. Used by `BathymetryService`.
- `classifyShallowEntry` (`lib/logic/shallow_entry.dart`) — classifies a `DepthProfile`
  (#216) into a `ShallowEntrySteepness` (gentle/moderate/steep/unknown), a rough
  non-swimmer indication of how quickly a beach's seabed drops away: read from the
  depth at a fixed 100m reference distance (`unknown` when that sample or a second
  valid sample is missing, never extrapolated). Also computes
  `firstShallowExitDistanceMeters`/`firstDeepDistanceMeters` — the first transect
  distance exceeding `shallowLimitMeters` (1.2m)/`deepLimitMeters` (2.5m).
- `shallowEntryStatusLabel`/`shallowEntryStatusColor`/`formatShallowEntrySummary`
  (`lib/logic/shallow_entry_status.dart`) — status word/color for a
  `ShallowEntrySteepness` (#217), in the same style as `wind_status.dart`, plus a
  formatted summary string for the water-depth tile/detail screen's headline value
  (e.g. "<= 1.2 m for 180 m"), falling back to "No data" for `unknown`.
- `shallowEntryVerdictLine`/`hasNoShallowZone`/`standUpDistanceLabel`/
  `deepFromDistanceLabel` (`lib/logic/shallow_entry_verdict.dart`) — issue #256's
  plain-language, non-swimmer-focused copy layered on top of `classifyShallowEntry`'s
  existing gentle/moderate/steep/unknown bands (no new thresholds): one bold verdict
  sentence per steepness (e.g. "Drops away quickly. Not suitable for non-swimmers."
  for `steep`), always paired with a fixed `depthApproximationCaveat` ("~115 m data.
  Not a safety guarantee. ..."); `hasNoShallowZone` flags the distinct case where the
  first valid sample is already deeper than `shallowLimitMeters` (there is data, it
  just starts deep), shown via `noShallowZoneMessage` instead of a fabricated shallow
  distance; `standUpDistanceLabel`/`deepFromDistanceLabel` describe where the
  stand-up-shallow/deep zones begin or end, in whichever unit `UnitSystem` wants.
  Never uses the word "safe". Used by `DepthDetailScreen` below.
- `BeachSurface`/`parseBeachSurface`/`beachSurfaceLabel`/`beachSurfaceLabelFor`
  (`lib/logic/beach_surface.dart`) — issue #392: parses a `Beach.surface` OSM value
  into `sand`/`pebbles`/`gravel`/`rock` (`null` for a missing or unrecognised value,
  e.g. grass, dirt, concrete) with an English label for each, shown on the beach info
  card ("Surface") and the Water depth screen ("Beach surface: ... (OpenStreetMap)").
  Never guessed.
- `NearshoreDepthEstimate` (`lib/logic/nearshore_depth_estimate.dart`) — issue #392's
  conservative estimate of the first-10 m depth for beaches with no on-site
  measurement, since no open dataset resolves that range (EMODnet's grid is ~115 m).
  `from(osmSurface, profile)` returns `null` unless the surface is recognised; a
  non-sand surface (pebbles/gravel/rock) yields `steepBeachType` (a qualitative "no
  depth estimate" warning, no numbers); sand uses the EMODnet depth at the 100m
  reference distance (`d`) to bound the 10m depth between a straight-line estimate
  (`linearFactor` 0.10 × `d`) and a `depth ~ distance^0.5` curve (`steepFactor` 0.32 ×
  `d`) — `range` when the upper bound stays under `deepWarningMeters` (1.2m), else
  `mayBeDeep` (a "may be waist-deep or more" warning, no numbers). `rangeText` rounds
  the low end down and the high end up to 0.1 so the shown range always contains the
  model's. These factors are provisional (documented in `docs/nearshore-estimate.md`)
  until checked against real measurements. Superseded by a real `MeasuredNearshoreDepth`
  when one exists for the beach (#390).
- `adviseOnShoes` (`lib/logic/beach_gear_advisor.dart`) — advises `advised`/
  `notNeeded`/`unknown` on bringing shoes/slippers, from a beach's OSM `surface` tag.
  Framed as advice, never as a fact. Goes through `parseBeachSurface`
  (`beach_surface.dart`) rather than keeping its own surface-string list, so an OSM
  alias ("shingle", "fine_gravel", "rocks") gets the same advice as its canonical
  value.
- `uvBandFor`/`uvBandLabel`/`uvProtectionHint`/`uvBandColor` (`lib/logic/uv_band.dart`)
  — classifies a UV index reading into the five WHO/EPA bands (low 0-2, moderate 3-5,
  high 6-7, very high 8-10, extreme 11+), with a label, a one-line sun-protection hint,
  and (#215) a status color per band. Used by the UV index detail screen's chart bands
  and (via `uvBandColor`) the Home UV index stat tile's status chip.
- `rainChanceWindows`/`rainChanceSummary` (`lib/logic/rain_windows.dart`) — groups an
  hourly rain-chance series into contiguous windows at/above a threshold (the
  `moderateRainChancePercent` constant from `swim_suitability.dart`, so the two never
  disagree) and renders them as a plain-language sentence, e.g. "Rain likely between
  14:00 and 17:00.", or "No rain expected today." when there are none. A `null` hour
  breaks a window's continuity without ever being treated as 0%. Used by the rain
  chance detail screen.
- `lib/logic/unit_preferences.dart` — the `UnitSystem` enum (`metric`/`imperial`) and
  conversion/formatting helpers (`formatWaveHeight`, `formatTemperature`,
  `formatWindSpeed`, plus the raw `metersToFeet`/`celsiusToFahrenheit`/`kmhToMph`
  converters).
- `niceTicks` (`lib/logic/chart_axis.dart`) — a pure "nice round number" axis-tick
  generator (D3's `ticks()` algorithm: a step of 1/2/5/10 times a power of ten),
  shared by `HourlyMetricChart` and `DepthProfileChart` so both charts' y-axis
  gridlines/labels land on the same kind of round values.
- `buildDailyOutlook`/`DailyOutlookEntry` (`lib/logic/daily_outlook.dart`) — issue
  #273: combines `WeatherCondition.dailyForecast` and `SeaCondition.dailyForecast`
  (Open-Meteo's `daily` arrays, matched by calendar date) into one ordered list of
  per-day outlooks, each scored with `scoreSwimSuitability` so a day's verdict can
  never disagree with the suggestion pill's own thresholds. A day with no matching
  sea entry just has a null wave height; dates are not re-sorted. Rendered by
  `DailyOutlookList` (see `lib/presentation/widgets`).
- `swimSafetyDisclaimerTitle`/`swimSafetyDisclaimer`
  (`lib/logic/swim_safety_disclaimer.dart`) — issue #271's fixed disclaimer copy
  ("A guide, not a guarantee" + a paragraph never claiming the suggestion pill's
  verdict is a safety guarantee, deferring to local flags/lifeguards), shown by
  `SwimSuggestionPill`'s info icon.

### `lib/logic/providers`

- `MarineProvider` (`lib/logic/providers/marine_provider.dart`) — a `ChangeNotifier`
  exposing `currentData` (`SeaCondition?`), `isLoading`, `error`. `fetchData(lat, lon)`
  calls `MarineRepository.getMarineData`. On the Home screen this is only triggered by
  pull-to-refresh (see below), not on initial load.
- `WeatherProvider` (`lib/logic/providers/weather_provider.dart`) — same shape as
  `MarineProvider`, wrapping `WeatherRepository.getWeatherData`. Fetched for the
  selected location (a restored pick, or the fixed Çeşme default on a first run or
  restore failure) as soon as the Home screen mounts.
- `FavoritesProvider` (`lib/logic/providers/favorites_provider.dart`) — persists the
  set of favorited beaches via `SharedPreferences`, keyed by `"name|city"` (beaches
  have no stable id). `toggleFavorite`/`isFavorite`/`favoritesAmong`.
- `UnitPreferencesProvider` (`lib/logic/providers/unit_preferences_provider.dart`) —
  holds and persists the user's `UnitSystem` choice via `SharedPreferences`, defaulting
  to metric.
- `NearbyBeachesProvider` (`lib/logic/providers/nearby_beaches_provider.dart`) — the
  glue for a single picked map location: `pickLocation(point)` debounces (400ms
  default) then resolves beaches via `BeachCache` (which only calls `OverpassService`
  on a cache miss/stale entry), and enriches them with marine data in one
  `MarineBatchService.fetchBatch` call. Exposes `beaches`, `seaConditionFor(beach)`,
  `isLoading`, `error`, and a `status` (`idle`/`loading`/`loaded`/`empty`/`error`).
  Guards against races from rapid picks and against calling `notifyListeners()` after
  disposal.
- `PlaceSearchProvider` (`lib/logic/providers/place_search_provider.dart`) — drives a
  place-search-by-name UI: debounces (400ms default) `search(query)` calls against
  `GeocodingService` and exposes `results`, `isLoading`, `error`, and a `status`
  (`idle`/`loading`/`loaded`/`empty`/`error`), following the same request-id/debounce/
  disposal-guard pattern as `NearbyBeachesProvider`. A blank query clears immediately
  with no debounce or network call.
- `ConditionAlertDispatcher` (`lib/logic/providers/condition_alert_dispatcher.dart`) —
  not a `ChangeNotifier` itself, but a listener built alongside the other providers
  (see `main.dart`) that watches `WeatherProvider`/`MarineProvider`, scores a
  `SwimVerdict` via `scoreSwimSuitability` on every update, and calls
  `NotificationService.show` whenever `ConditionAlertService.shouldAlert` fires.
  Tracks the last-seen coordinates itself so a location switch (map tap or search
  pick) resets the verdict baseline instead of looking like a transition; the
  baseline and the alerts-enabled toggle (`setAlertsEnabled`) are persisted via
  `SharedPreferences`. Issue #267 wires that toggle to a visible "Alerts" switch in
  the Home screen's overflow menu (see `HomeScreen` below) — on by default.
- `DepthProvider` (`lib/logic/providers/depth_provider.dart`) — a `ChangeNotifier`
  driving the Home water-depth tile/detail screen (#217): `fetchForBeach(beach)`
  fetches (or reuses `DepthCache`'s cached result for) a `DepthProfile` for whichever
  beach Home currently keys its depth tile off of (the nearest fetched beach, or an
  explicit Search pick), mirroring `MarineProvider`'s "last request wins" pattern — a
  no-op if called again for the same beach, and a request token guards a superseded
  fetch's result from overwriting a newer one. `null` (no beach to key a transect off
  of) clears `profile` to `DepthProfile.unavailable()` with no network call.

### `lib/logic/background_alert_task.dart`

Issue #359's background half of the "conditions turned favorable" notification — the
`ConditionAlertDispatcher` above only fires while the app is running:

- `runBackgroundAlertCheck` — fetches weather + marine data for the persisted
  selected location (`lib/data/selected_location_prefs_keys.dart`'s keys, the same
  ones `HomeScreen` persists on every pick) and shows a notification on exactly the
  same caution/poor/unknown → good transition `ConditionAlertService.shouldAlert`
  already defines for the foreground dispatcher — no new threshold, no new
  notification channel. No-ops (no fetch, no notification) when alerts are disabled
  or no location has ever been picked; never throws, so a fetch or notification
  failure is swallowed rather than crashing the background task or showing a false
  notification.
- `BackgroundScheduler`/`WorkmanagerBackgroundScheduler`/`NoopBackgroundScheduler`/
  `buildBackgroundScheduler` — an injectable wrapper around the `workmanager`
  plugin, so tests never touch a real platform channel. `buildBackgroundScheduler`
  wires the real scheduler (a periodic task, `backgroundAlertCheckFrequency` = 15
  minutes, Workmanager's own floor for periodic work) on **Android only**; iOS/web/
  desktop get a no-op (iOS's BGTaskScheduler support is real in the `workmanager`
  package but unverified in this environment, and web/desktop have no equivalent
  "while the app isn't open" execution model for this plugin to hook into).
- `backgroundAlertCallbackDispatcher` — the Workmanager entry point
  (`@pragma('vm:entry-point')`), invoked by the OS in a separate background
  isolate; it builds its own `SharedPreferences` and repositories rather than
  reusing `main()`'s long-lived instances, which don't exist in that isolate.
- `SchedulingConditionAlertDispatcher` — extends `ConditionAlertDispatcher` so
  flipping the Home screen's "Alerts" switch (the only call site of
  `setAlertsEnabled`) also registers/cancels the periodic background check via a
  `BackgroundScheduler`, without forking or re-wiring the base dispatcher's own
  foreground listening logic. Also syncs on construction, matching whichever state
  the toggle was already persisted in, and swallows any scheduler error so a
  `Workmanager` plugin/platform failure never stops the toggle (or app startup)
  from working. `main()` wires this in place of a plain `ConditionAlertDispatcher`.

### `lib/presentation/widgets`

Reusable widgets built against `docs/design.md`:

- `StatTile` (`stat_tile.dart`) — icon + label + a large value with its unit as a
  visually secondary run (#215, via `Text.rich`/separate `TextSpan`s, with a
  per-metric separator so a percent unit attaches with no space) + an optional short
  colored status chip (`statusLabel`/`statusColor`, e.g. "Calm", "High" — must be
  supplied together) + an optional muted trend indicator (`trendDirection`/
  `trendDelta`, also must be supplied together; omitted entirely for a metric with no
  meaningful delta, e.g. water depth's spatial reading). Used for all nine tiles of
  the Home screen's 3×3 stat grid (issue #251, via `StatTileGroup` below) — none of
  them currently supply a trend indicator, only the detail screens do. Optionally
  `onTap` (used by every stat tile to open its own detail screen).
- `StatTileGroup` (`stat_tile_group.dart`) — issue #251: one labelled row of the Home
  screen's 3×3 stat grid — a small uppercase `text.secondary` heading (icon + label,
  e.g. "Sea"/"Current"/"Air") over exactly three equal-width `StatTile`s side by side
  (`Expanded`, so each shares the row's width equally; the row's height follows its
  tallest tile). Pure presentational widget. `HomeScreen` renders three of these
  (Sea/Current/Air, see below), separated by a thin divider, replacing the pre-#251
  2×2 stat grid and the separate `SeaConditionsRow` widget (removed).
- `HourlyForecastItem` (`hourly_forecast_item.dart`) — time label + colored weather
  icon (day/night variant chosen from the entry's own `time`, not the device clock) +
  bold temperature, used in the Home screen's scrollable hourly row. An optional
  `conditionDescription` (e.g. `weatherCodeDescription(entry.weatherCode)`, passed by
  `HomeScreen`) wraps the whole item in one `Semantics` node reading "3PM: Partly
  Cloudy, 28°C"; null keeps today's behavior with no added node (#486).
- `SearchField` (`search_field.dart`) — the rounded "paper" search input.
- `LocationMapCard` (`location_map_card.dart`) — the rounded "paper" map card: a real
  `FlutterMap` (OpenStreetMap tiles), a docked bottom location bar. Owns its own
  `MapController` (#238), so a `center`/`selectedBeach` change from outside actually
  moves the camera (previously `MapOptions.initialCenter` only applied on first
  build) — fitting to the beach's geometry bounds when it has 2+ points, otherwise
  centering at a zoom that keeps amenity markers visible. `selectedBeach`'s
  polygon/line gets a distinct white, thicker border among the gold overlays. When
  given a `NearbyBeachesProvider`, the map becomes interactive: tapping it calls
  `pickLocation`, draws a 20km search-radius circle around the pick, and renders the
  resulting beaches as gold polygons/lines (capped at 40 overlays, nearest-first) via
  `PolygonLayer`/`PolylineLayer`, and (via `onLocationPicked`) reports the pick up to
  the caller. At zoom >= 12 (`kAmenityMarkersMinZoom`), each visible beach's amenities
  are drawn as `AmenityMarker` pins (hidden below that zoom to avoid visual noise),
  with an `AmenityLegend` toggle row and a tap-to-select info card showing the
  amenity's name/kind and distance from the pick. When given a `PlaceSearchProvider`,
  a search icon in the location bar expands into a live place-name search (loading/
  empty/error/loaded); selecting a result recenters the map and reports the pick via
  `onLocationPicked` with the place's real name, exactly as a map tap would (issue
  #158). Includes an `OsmAttribution` credit in the bottom-left corner. An `edgeToEdge`
  flag (default `false`, issue #291) swaps the rounded card and docked bar for just the
  bare map and its overlays (tile layer, beach polygons/lines, amenity markers/legend,
  attribution — unchanged), filling whatever space the parent gives it and enforcing
  zoom between `kLocationMapMinZoom` and the new `kLocationMapMaxZoom` (19, the
  standard OSM raster tile cap). `HomeScreen` is the only caller and always passes
  `true`, building its own floating search field and overflow menu (see `HomeScreen`
  below) instead of this widget's docked bar/search icon, which remain as-is for the
  default, non-`edgeToEdge` mode.
- `AmenityMarker`/`amenityColor`/`amenityIcon`/`amenityLabel`
  (`amenity_marker.dart`) — a single colored circular pin per `AmenityKind` (orange
  cafe, blue toilets/shower/changing room, blue-grey "P" parking, teal beach club, red
  lifeguard), optionally showing a short name/kind label underneath at close zoom, and
  growing/brightening when selected.
- `AmenityLegend` (`amenity_legend.dart`) — a horizontally scrollable row of toggle
  chips, one per amenity kind actually present on the map; tapping one hides/shows
  that kind's markers.
- `OsmAttribution` (`osm_attribution.dart`) — a small "© OpenStreetMap contributors"
  credit required by OSM's ODbL license, tapping it opens the OSM copyright page.
  Exposes a `Semantics` node (button, label, tap action) so screen readers can
  announce and activate it (#420, #421).
- `SwimSuggestionPill` (`swim_suggestion_pill.dart`) — renders a `SwimVerdict` (from
  `scoreSwimSuitability`) as the Home screen's "smart suggestion pill", colored per
  `verdict_palette.dart`'s `paletteForVerdict` (green/orange/red-orange/neutral grey,
  each contrast-checked against WCAG AA). Issue #271: a trailing info icon (a plain
  `GestureDetector`, not `IconButton`, so it never grows the pill taller than its own
  leading icon) opens a bottom sheet with `swim_safety_disclaimer.dart`'s fixed
  disclaimer copy.
- `CloudBackdrop` (`cloud_backdrop.dart`) — a faint, deterministic (no `Random()`, no
  animation) blurred-cloud texture painted behind the Home header with
  `CustomPainter`, replacing the mockup's missing photographic asset. Wrapped in
  `IgnorePointer` (never intercepts taps) and `RepaintBoundary` (isolated from the
  scrolling content below it).
- `BeachResultCard` (`beach_result_card.dart`) — the Search screen's result-sheet row
  (also reused, with a custom `onTap` and fully-rounded `borderRadius`, #238, for
  Home's compact post-pick info row): beach name/subtitle, a weather icon/temperature,
  a favorite-toggle heart (when a callback is supplied), and — once any beach info is
  supplied — a two-column block of
  plain-text info lines (entry fee, wave height, water temperature, shoe advice, car
  park, beach club, café). Unit-aware via `UnitSystem`. Every field renders "No data"/
  "Unknown" rather than inventing a value when the source has none. An optional
  `showDepthSummary` flag (issue #257, default `false`) adds a one/two-line water-depth
  / non-swimmer summary row under the header: a colored verdict line
  (`shallowEntryVerdictLine`) plus a secondary line pairing `standUpDistanceLabel` (when
  known) with the shortened `depthApproximationCaveatShort`, or "Depth: checking…"/
  "Depth: no data" while `isDepthLoading`/with no profile — never a guessed verdict.
  `onDepthTap` opens the full water-depth detail screen, where the complete
  `depthApproximationCaveat` is shown. Only `HomeScreen`'s selected-beach info row
  (issue #294) passes `showDepthSummary: true`; `SearchScreen`'s result list never
  fetches a per-result depth profile and renders exactly as before.
- `MetricDetailScaffold` (`metric_detail_scaffold.dart`) — the shared layout for every
  per-metric detail screen (pressure, UV index, rain chance, wind, wave height, water
  temperature, current, water depth — all implemented, see the screens below): a back
  button + title, a hero value with optional unit/trend line, a chart slot, a min/now/
  max summary row, and an explanation paragraph.
- `HourlyMetricChart` (`hourly_metric_chart.dart`) — a reusable hourly line chart
  (`CustomPaint`-based, no charting package) for the metric detail screens: a value
  scale on the y-axis and hourly time labels on the x-axis, a "Now" marker, optional
  horizontal threshold lines, an optional filled area band, optional fixed colored
  value-range bands (`HourlyChartValueBand`, painted as full-width background strips
  behind everything else — e.g. the UV index screen's risk bands), and gaps (never a
  fabricated zero) wherever an hour's value is `null`. An optional `semanticLabel`
  (e.g. "Hourly wind speed chart") wraps the chart in a `Semantics(image: true)`
  node so screen readers get a short description instead of silence; every metric
  detail screen that uses this chart now passes one. `null` omits the wrapper.
- `DepthProfileChart`/`DepthProfileChartPainter` (`depth_profile_chart.dart`) — the
  water-depth detail screen's chart (#217): x = distance from shore, y = depth drawn
  increasing *downward* (matching a real seabed cross-section, the opposite of
  `HourlyMetricChart`'s convention), with reference lines at `shallowLimitMeters`/
  `deepLimitMeters`. A `null` `DepthSample.depthMeters` (land/NoData) is a gap in the
  line, never a fabricated `0`. `CustomPaint`-based like `HourlyMetricChart`, no
  charting package. Takes the same optional `semanticLabel` as `HourlyMetricChart`,
  passed as "Seabed depth profile from shore" by the water-depth detail screen.
- `DepthCrossSection`/`DepthCrossSectionPainter` (`depth_cross_section.dart`) — issue
  #256's human-scale side-view graphic on the water-depth detail screen, sitting
  above `DepthProfileChart`: water surface on top, three tinted bands matching
  `shallow_entry_status.dart`'s stand-up/getting-deep/over-head colors, a **dashed**
  seabed line through the real (non-null) `DepthSample`s only (dashed throughout,
  since even the segment between two ~115 m grid points is an inferred
  approximation, not a surveyed reading), and up to `maxPersonSilhouettes` (3)
  standing-person silhouettes (scaled to `referenceAdultHeightMeters`, 1.7 m) placed
  only at real sample distances, shown part-submerged once the depth there exceeds
  that reference height. A `null` depth (land/NoData) is a gap, exactly like
  `DepthProfileChart`. `CustomPaint`-based; the painter is public so widget tests can
  inspect its fields directly instead of asserting on pixels.
- `MeasuredNearshoreDepthCard`/`measuredDepthCaveat`/`formatMeasuredDate`/
  `formatMeasuredDepth` (`measured_nearshore_depth_card.dart`) — issue #390: the
  Water depth detail screen's "Near the shore" block for a beach with a
  `MeasuredNearshoreDepth` entry — a green "MEASURED" badge, the measurement date/
  measurer/method, one chip per reading (distance from the water, depth — whole
  centimeters under 1m, meters with two decimals from 1m, or feet for imperial), what
  the distances are measured from, an optional note, and a fixed caveat that depths
  change with waves/season/water level and are a guide for that day, not a safety
  guarantee.
- `BeachSurfaceRow`/`NearshoreEstimateCard`/`nearshoreEstimateText`/
  `nearshoreEstimateCaveat` (`nearshore_estimate_card.dart`) — issue #392:
  `BeachSurfaceRow` renders the beach's OSM surface ("Beach surface: Sand
  (OpenStreetMap)") on the Water depth screen; `NearshoreEstimateCard` renders the
  "First 10 m from the water" block for a beach with no on-site measurement — an amber
  "ESTIMATE" badge, the estimate sentence from `NearshoreDepthEstimate`, and a fixed
  caveat that it is derived from the surface and the ~115m depth data, not measured,
  and the water can be deeper than it says.
- `ForecastAlertList` (`forecast_alert_list.dart`) — a list of upcoming
  `ForecastAlert`s (from `buildForecastAlerts`): one row per alert (a type icon colored
  by severity, the alert's message — itself day-prefixed per #252, see
  `buildForecastAlerts` above — and, unless `wrap` is set, a compact time-window
  label underneath, separately prefixed with a day label, e.g. "Tomorrow", when the
  alert isn't on today's calendar date, #229), sorted most-severe-first via
  `sortAlertsBySeverity`. An optional `nextHourNote` (#229, from `buildNextHourNote`)
  renders first as a visually distinct "Next hour" row (a tinted icon circle, no
  time-window line) — it can be shown even when `alerts` is empty (e.g. after sunset,
  since it is never daylight-filtered). Renders nothing when both are empty/null,
  leaving no gap. A `wrap` flag (issue #289, default `false`) switches every row's
  message from one-line/ellipsized to fully wrapped text with no line cap. Issue #289
  moved the full per-type alert list off Home onto a dedicated `ForecastScreen` (see
  below): `HomeScreen` now only ever feeds this widget an empty `alerts` list plus its
  single `nextHourNote`, with `wrap: true`; `ForecastScreen` feeds it the complete,
  severity-sorted `alerts` list (also `wrap: true`) and no note.
- `DailyOutlookList` (`daily_outlook_list.dart`) — issue #273's "7-14 day outlook"
  section, one row per `DailyOutlookEntry` (see `lib/logic/daily_outlook.dart`): a
  weekday label (`dayLabelFor`, "Today" for the entry matching the current calendar
  day, else a three-letter weekday name), a swim-verdict icon/color via
  `paletteForVerdict`, the verdict's full message (no line cap — it wraps onto as many
  lines as it needs), and the day's high/low temperature (pre-formatted by the caller,
  so the widget itself stays unit-agnostic). Each row is wrapped in one `Semantics`
  node combining the day label, verdict message, and high/low temperature into a
  single announcement (#485). A plain `Column`, not its own scroll view.
  Issue #289 moved this section off Home onto the dedicated `ForecastScreen` (see
  below), whose body is already one `SingleChildScrollView`.

### `lib/presentation/theme`

- `verdict_palette.dart` — `paletteForVerdict(SwimSuitabilityLevel)`, the pure mapping
  from a swim verdict to its `VerdictPalette` (gradient + foreground color + icon) used
  by `SwimSuggestionPill`.

### `lib/presentation/navigation`

- `detail_routes.dart` — `buildDetailRoute(DetailMetric metric, ...)` builds the
  `MaterialPageRoute` (named `/detail/<metric>`) for a tapped Home/Sea-section stat
  tile. Every `DetailMetric` value (`pressure`, `uvIndex`, `rainChance`, `wind`,
  `waveHeight`, `waterTemperature`, `current`, `depth`) is wired to its own screen.
  Most read the `hourly` (`WeatherHourly`) series; `waveHeight`/`waterTemperature`/
  `current` instead read `seaHourly` (`SeaCondition.hourly`, marine data); `current`
  additionally takes `currentDirectionValue` and `seawardBearingDegrees` for its
  drift-out warning. `depth` (#217) instead takes `depthProfile`, `beach` and
  `currentWaveHeightMeters` — it has no hourly series at all. `unitSystem` carries the
  display-unit preference to every metric that has a unit.

### `lib/presentation/screens`

- `HomeScreen` (`lib/presentation/screens/home_screen.dart`) — issue #291's map-first
  layout for a **selected location**. A full-screen `LocationMapCard` (its
  `edgeToEdge` mode, see above — the same map, overlays and attribution as before,
  just without the card chrome/docked bar) fills the whole screen behind everything
  else. A floating `SearchField` (wired to `PlaceSearchProvider`, replacing the former
  in-map-card search-icon toggle) sits always-visible at the top; its trailing button
  opens the overflow menu — "Beaches" opens `SearchScreen`, "Compare beaches" (#274,
  when 2+ nearby beaches are fetched) opens a selection sheet then
  `CompareBeachesScreen` for the chosen 2-3, "Use my location" and "Units"/"Alerts"
  (#267, toggling `ConditionAlertDispatcher`'s notification) show when their
  providers/services are supplied — the same menu the old docked location bar's "..."
  button used to open. Floating circular "my location" (hidden without a
  `DeviceLocationService`) and +/- zoom buttons sit on the map's right edge, sharing
  one `MapController` with the map itself; the zoom buttons call the top-level
  `zoomMapBy(controller, delta)`, clamped to `kLocationMapMinZoom`/
  `kLocationMapMaxZoom` (the same ceiling/floor a pinch gesture on the map itself
  enforces).

  A `DraggableScrollableSheet` (`_sheetMinSize` 0.34, `_sheetMaxSize` 0.90, snapping
  between the two, `_sheetExpanded` flipping at their midpoint) holds the selected
  location's details. Collapsed, it shows a grab handle, the header (place name +
  temperature, issue #253), `SwimSuggestionPill`, at most one note — the single
  next-hour note from `buildNextHourNote`, via `ForecastAlertList` with an empty
  `alerts` list (issue #289) — the "Sea" `StatTileGroup` (wave height, water
  temperature, water depth — #217), and a "swipe up for all details" hint. Dragged up,
  it adds the condition row (description, high/low), the beach picked from Search's
  compact info row (#214, see below) when there is one, the "Current" (current speed,
  current direction with its shore-relation label, wave direction — no tap target) and
  "Air" (wind speed, rain chance, UV index) `StatTileGroup`s, the hourly forecast row
  (trimmed to the next 24 entries from "now"), and a "Forecast and 7-14 day outlook"
  entry row. All nine stat tiles are one visual size, none showing a trend indicator
  (only the detail screens do), each tappable to its own detail screen except wave
  direction.

  When `NearbyBeachesProvider`'s search answers with no beach within its radius (the
  selected point is inland or far out at sea), the suggestion pill and the "Sea"
  tiles are suppressed instead of showing a guessed verdict: the pill reads "Far from
  the coast — pick a beach." and the Sea tiles show "No data", while the weather
  header and forecast keep updating normally. Not shown while the nearby-beaches
  search is still loading or has failed — only on a definite "no beaches here".

  Tapping the next-hour note or the "Forecast and 7-14 day outlook" row pushes
  `ForecastScreen` (see below) with a snapshot of the already-computed
  `forecastAlerts`/`dailyOutlook` — issue #289's decision to show at most one note on
  Home itself (never replaced by a daylight alert when there is none) and move the
  full per-type alert list and the "7-14 day outlook" to that dedicated screen. Issue
  #273 widened both `WeatherApiService`/`MarineApiService` requests to
  `forecast_days=14`, so every near-term-only consumer of the raw `hourly` series (the
  hourly row, `buildForecastAlerts`, `buildNextHourNote`) is first capped to the next
  ~24 hours (issue #280 fixed a regression where this cap was missing) — the outlook
  itself reads the separate, uncapped `dailyForecast` array. A `CloudBackdrop` sits
  behind everything in both the loaded and loading/error layouts.

  The header's title (issue #253 — superseding the mockup's hard-coded "My Location",
  which was misleading since the app has no device GPS of its own, see #254) is the
  selected location's own real place name, with a `text.secondary` coordinates
  subtitle shown underneath only when it says something the title doesn't already (a
  bare map tap's place name already IS its formatted coordinates, so a second,
  identical line is skipped). The selected location starts at a fixed Çeşme default,
  is replaced by whatever the user taps on the map or picks via the floating search
  field, and is persisted via `SharedPreferences` and restored on the next app start;
  every fetch (weather, marine, nearby beaches) and the header/place name follow it,
  never a fixed city once a pick has happened. Shows a full-screen loading spinner or
  error message (driven by `MarineProvider`) before the first successful load;
  pull-to-refresh (the sheet's own `RefreshIndicator`) re-fetches both
  `MarineProvider` and `WeatherProvider` for the selected location without tearing
  down the screen. Also derives the nearest beach to the selected location (by real
  distance — `NearbyBeachesProvider.beaches` is in Overpass element-id order, not
  distance order), or uses a beach explicitly picked from Search (#238, via
  `SearchScreen`'s `Navigator.pop<Beach>`) in preference to it — that beach's seaward
  bearing feeds the "Current" group's shore-relation labels, and the same beach
  (`isSameBeach`-compared) is what `DepthProvider.fetchForBeach` is called with for the
  water-depth tile, and (via `_measuredDepthFor`, given a `MeasuredDepthRepository`,
  #390) what is looked up for that same beach's `measuredNearshoreDepth`, passed to
  `DepthDetailScreen` alongside the `DepthProvider` profile. A beach picked from
  Search is rendered, once the sheet is
  expanded, as a compact `BeachResultCard`-based info row below the condition row
  (`_buildSelectedBeachInfo`) — which now (issue #294) also opts into
  `BeachResultCard`'s `showDepthSummary`, rendering a one/two-line depth/non-swimmer
  verdict wired to the same `DepthProvider`/beach the water-depth stat tile already
  reads, so Home and the selected-beach card never disagree; tapping it opens the same
  `DepthDetailScreen` route as that tile. Issue #254: given a `DeviceLocationService`,
  both the overflow menu and the dedicated floating button show "Use my location"
  (hidden entirely without one) — the *only* thing that can ever trigger a location
  permission prompt, and only because the user just tapped it. On success the device
  position is treated exactly like a map pick (header, weather, marine data,
  persistence), plus an explicit `nearbyBeachesProvider.pickLocation` call (mirroring
  `_handleBeachPicked`, since this pick doesn't go through `LocationMapCard`'s own tap
  handler either). On failure (permission denied, location services off, or any other
  platform error) the current pick is left untouched and a short `SnackBar` explains
  why. Given a `ReverseGeocodingService`, both that device-location pick and a plain
  map tap are reported with `location_map_card.dart`'s coordinate label first (so the UI
  updates immediately, matching the existing map-tap behavior), then — guarded by a
  request token so a stale lookup from an *earlier* pick can never overwrite a newer
  one — upgraded asynchronously to a real resolved city name if/when that lookup
  succeeds, without blocking the weather/marine fetch already in flight for the same
  pick.
- `ForecastScreen` (`lib/presentation/screens/forecast_screen.dart`) — issue #289: a
  dedicated screen replacing Home's old inline per-type alert list and "7-14 day
  outlook" section, with two sections: **Alerts** (every upcoming `ForecastAlert` from
  `buildForecastAlerts`, via `ForecastAlertList` with `wrap: true` — severity sorted,
  full message text wrapped rather than ellipsized, "No alerts" when there are none)
  and **7-14 day outlook** (`DailyOutlookList`, full verdict message wrapped, each
  day's high/low). Same dark `bg.base`/`bg.gradientBottom` gradient and small-uppercase
  section-label style as the metric detail screens, with a back button, but not built
  on `MetricDetailScaffold` itself — it has no single hero value or chart. Pushed from
  `HomeScreen` with a snapshot of the selected location's already-computed
  `forecastAlerts`/`dailyOutlook` (no separate fetch), reachable by tapping the
  next-hour note or the expanded sheet's "Forecast and 7-14 day outlook" row — it
  always reflects whichever location was selected on Home at that moment, rather than
  holding a live provider reference of its own.
- `CompareBeachesScreen` (`lib/presentation/screens/compare_beaches_screen.dart`) —
  issue #274, redesigned in #401 to match the rest of the app: a dark navy gradient
  background and one `_BeachCompareCard` per beach (2-3, in display order) rather than
  a side-by-side table — the beach's name/city, its own swim verdict message in a
  gradient colored per `verdict_palette.dart` (so a grey/cool/rough beach no longer
  reads like a good one), and wave height/wind/water temperature/depth as a 2x2 grid
  of metric tiles. Wave height and water temperature come from the already-fetched
  `SeaCondition`s the caller passes in (`NearbyBeachesProvider.seaConditionFor`'s
  single batched marine request); wind (an injected `WeatherRepository`) and the
  depth/non-swimmer status word (an injected `BathymetryService`, via
  `classifyShallowEntry`/`shallowEntryStatusLabel`) are fetched per beach — the two
  inputs the batch call doesn't cover. Either repository/service may be omitted (e.g.
  in a test), leaving those tiles as "No data" instead of loading forever. A "Best
  today" badge marks the one beach that is strictly best (`_bestBeach`: verdict level,
  then lower wave height, then lower wind), only once every beach's weather has
  loaded and the top verdict is `good` — a tie or an all-caution/poor day flags
  nothing. Beaches are keyed by name+coordinates (`beachIdentityKey`), not name alone,
  since OSM often gives several beaches the same "Unnamed beach" name. Pushed from
  `HomeScreen`'s overflow menu's "Compare beaches" entry.
- `SearchScreen` (`lib/presentation/screens/search_screen.dart`) — composed from
  `SearchField` + a `BeachResultCard` list. Backed by `NearbyBeachesProvider.beaches`
  when supplied, else `staticBeaches`. Tapping a beach card pops the screen with that
  `Beach` (#238, `Navigator.pop<Beach>`), which `HomeScreen` treats exactly like a map
  pick. Filters the list by name/city substring as the
  user types, and (when a `FavoritesProvider` is supplied) to favorites-only via a
  header star toggle. When a `PlaceSearchProvider` is supplied, typing also shows a
  "Places" section (any place by name, not just nearby/static beaches) above the beach
  list; tapping a place re-centers `NearbyBeachesProvider` on it. Shows
  `NearbyBeachesProvider`'s loading/error states. Supports pull-to-refresh via an
  injected `onRefresh` callback.
- `PressureDetailScreen` (`lib/presentation/screens/detail/pressure_detail_screen.dart`)
  — the day's hourly sea-level pressure as an `HourlyMetricChart` with a "Now" marker
  and a low-pressure threshold line, a min/max/now summary, and a rising/steady/
  falling trend (`classifyPressureTrend`, comparing "now" to 3 hours earlier). Since
  #217 replaced the Home pressure tile with the water-depth tile below, this screen
  and its `DetailMetric.pressure` route still exist (and are still tested) but are no
  longer reachable from the stat grid.
- `DepthDetailScreen` (`detail/depth_detail_screen.dart`) — the water-depth / shallow-
  entry detail screen (#217, extended by #256): a hero value from
  `formatShallowEntrySummary`, a status chip from
  `shallowEntryStatusLabel`/`shallowEntryStatusColor`, then (issue #256) one bold
  plain-language non-swimmer verdict line (`shallowEntryVerdictLine`) always paired
  with a fixed approximation caveat, a `BeachSurfaceRow` when the beach's OSM surface
  is known (#392), then — a real measurement wins over an estimate — either a
  `MeasuredNearshoreDepthCard` for a beach with a `MeasuredNearshoreDepth` entry (#390)
  or a `NearshoreEstimateCard` for the conservative first-10 m `NearshoreDepthEstimate`
  (#392, sand only; shown only when there is no measurement and the estimate model has
  something honest to say), the `DepthCrossSection` human-scale side-view
  graphic, a stand-up/deep-from distance label pair (or a "no shallow zone" message
  when the data starts deep, `shallow_entry_verdict.dart`), the #217 context list
  (lifeguard presence, current wave height, and the Ocean Current screen's drift-out
  warning when the current is heading offshore above its threshold — each item
  renders only when its data exists), and the existing numeric `DepthProfileChart`
  below all of that (not replaced by the cross-section, kept alongside it). The
  min/now/max row is repurposed for the spatial profile (shallowest/the 100m
  reference depth/deepest valid reading, rather than a time series). Ends with an
  EMODnet attribution line following EMODnet's terms of use (EU-owned, CC BY 4.0, not
  for navigation, EMODnet Digital Bathymetry DTM 2024 completed with GEBCO 2024/IBCAO
  V4). Pushed from `HomeScreen`'s water-depth `StatTile`.
- `UvIndexDetailScreen` (`detail/uv_index_detail_screen.dart`) — the day's hourly UV
  index as an `HourlyMetricChart` with the five `uv_band.dart` risk bands colored in
  via `valueBands`, a "Now" marker, a min/max/now summary, and `uvProtectionHint` for
  the current band. Pushed from the Home UV index `StatTile`.
- `WindDetailScreen` (`detail/wind_detail_screen.dart`) — the day's hourly wind speed
  and gusts (a second chart, shown only when at least one hour has gust data) with the
  20/40 km/h calm/moderate/strong thresholds imported from `swim_suitability.dart`.
  Pushed from the Home wind speed `StatTile`.
- `RainChanceDetailScreen` (`detail/rain_chance_detail_screen.dart`) — the day's hourly
  rain probability with the 40%/70% thresholds from `swim_suitability.dart` and a
  plain-language summary of the day's rain window(s) from `rain_windows.dart`. Pushed
  from the Home rain chance `StatTile`.
- `WaveHeightDetailScreen` (`detail/wave_height_detail_screen.dart`) — the day's hourly
  wave height (from `SeaCondition.hourly`) with the 0.6 m/1.2 m choppy/rough
  thresholds from `swim_suitability.dart`, plus wave period and direction per hour
  underneath. Shows "No data for this location." instead of an empty chart when the
  whole series is null. Pushed from the Home screen's Sea group's wave height tile.
- `WaterTemperatureDetailScreen` (`detail/water_temperature_detail_screen.dart`) — the
  day's hourly sea surface temperature with four comfort bands (below 16°C cold,
  16-20°C cool, 20-24°C pleasant, above 24°C warm) and a comfort hint; same "no data"
  handling as the wave height screen. Pushed from the Home screen's Sea group's water
  temperature tile.
- `CurrentDetailScreen` (`detail/current_detail_screen.dart`) — the day's hourly ocean
  current speed as a chart plus a per-hour direction arrow strip, and a prominent
  drift-out warning banner when the current flows away from shore (via
  `wave_shore_relation.dart`'s `classifyDirection`) at or above 2.0 km/h
  (`driftOutWarningSpeedKmh`, from NOAA swimmer-safety guidance). With no beach
  geometry or direction data, the status line says so instead of inventing a shore
  relation; names Open-Meteo's ocean current grid as coarse/often empty near shore
  when there's no data at all. Pushed from the Home screen's Current group's speed/
  direction tiles.

Every screen above shares `MetricDetailScaffold`/`HourlyMetricChart` (see
`lib/presentation/widgets`) and is reached only via `buildDetailRoute`
(`lib/presentation/navigation/detail_routes.dart`).

### `lib/main.dart`

- `main()` — initializes Flutter bindings, loads `SharedPreferences`, creates one
  shared `http.Client`, builds a `NearbyBeachesProvider` (`OverpassService` +
  `BeachCache` + `MarineBatchService`), a `UnitPreferencesProvider`, a
  `PlaceSearchProvider` (`GeocodingService`), a `DepthProvider` (#217:
  `BathymetryService` + `DepthCache`), a `DeviceLocationService` (#254:
  `GeolocatorDeviceLocationSource`), a `ReverseGeocodingService` via
  `buildReverseGeocodingService` (#254: `GeocodingPlacemarkLookup` + `ReverseGeocodeCache`,
  or `null` on web — #354) and a `MeasuredDepthRepository` via `MeasuredDepthRepository.load()`
  (#390, reading the bundled `assets/measured_depths.json`); also builds the
  `MarineProvider`/`WeatherProvider` instances here (rather than leaving it to
  `MarineApp`'s default) so it can start a `NotificationService` and a
  `SchedulingConditionAlertDispatcher` (#359, wired with `buildBackgroundScheduler()`)
  listening to those same instances before `runApp`, then runs `MarineApp` with all
  of them.
- `MarineApp` — the root widget. Creates `MarineProvider`/`WeatherProvider` via
  `MultiProvider`/`ChangeNotifierProvider` and hosts `HomeScreen` inside a
  `MaterialApp`, forwarding the `UnitPreferencesProvider`/`NearbyBeachesProvider`/
  `PlaceSearchProvider`/`DeviceLocationService`/`ReverseGeocodingService` passed into
  `main()`. Every optional provider/service defaults to `null`, so existing widget
  tests that construct `MarineApp` without them still render the pre-wiring layout
  (for `DeviceLocationService`: no "Use my location" entry at all).

## State flow

On mount, `HomeScreen` restores a previously-picked location from `SharedPreferences`
(falling back to the fixed Çeşme default on a first run or a restore failure), then
calls `WeatherProvider.fetchData` and `NearbyBeachesProvider.pickLocation` for that
selected location (post-frame, to avoid notifying an ancestor mid-build).
`WeatherProvider`/`MarineProvider` are `ChangeNotifier`s updated through their
repository → service → Open-Meteo API chain; `HomeScreen` listens to both (plus
`UnitPreferencesProvider` and `NearbyBeachesProvider`, the latter so the "Current"
group's shore-relation bearing appears once beaches resolve) and rebuilds on change.
`MarineProvider.fetchData` is **not** called on initial load — only on pull-to-refresh
or a fresh location pick — so `SwimSuggestionPill`'s wave-height input and the Sea/
Current groups' marine-driven tiles are typically "No data" until one of those
happens; `MarineProvider` is otherwise used for the initial loading/error shell.

Tapping the map (or picking a place via the floating search field, issue #291) calls
`HomeScreen._handleLocationPicked`: it updates the selected location/place name
immediately, re-fetches `WeatherProvider`/`MarineProvider` for the new point, and
persists the pick via `SharedPreferences` so it survives an app restart.
`NearbyBeachesProvider.pickLocation` (debounced) is called directly by
`LocationMapCard`'s own tap handler and resolves beaches via `BeachCache` →
`OverpassService` → the Overpass API, maps them with `mapOverpassToBeaches`, then
enriches them with a single `MarineBatchService` call; it notifies `LocationMapCard`
(which redraws the beach/amenity overlay) and, once the user opens `SearchScreen`
(via the floating search field's overflow menu → "Beaches"), that screen too.
`PlaceSearchProvider.search` (debounced) resolves place matches via `GeocodingService`,
used by both the floating search field and `SearchScreen`'s "Places" section;
selecting a result calls `NearbyBeachesProvider.pickLocation`/`onLocationPicked` with
its coordinates instead of a raw map tap. `FavoritesProvider` and
`UnitPreferencesProvider` are each created once SharedPreferences is available and
persist across restarts.

Tapping any Home stat tile or Sea-section tile pushes a route from `buildDetailRoute`,
passing that metric's hourly series and current value from the already-loaded
`WeatherCondition`/`SeaCondition` — no separate fetch. Tapping the next-hour note or
the expanded sheet's "Forecast and 7-14 day outlook" row (issue #289) instead pushes
`ForecastScreen` with a snapshot of the already-computed `forecastAlerts`/
`dailyOutlook` — likewise no separate fetch.

`ConditionAlertDispatcher` (started in `main()` before `runApp`) listens to the same
`WeatherProvider`/`MarineProvider` instances independently of the widget tree: on
every update it scores a `SwimVerdict` and, through `NotificationService`, fires a
local notification whenever `ConditionAlertService` says the verdict just turned
favorable for the currently selected location.

Issue #254: tapping the overflow menu's "Use my location" entry (or the dedicated
floating button next to the zoom controls) calls `HomeScreen._handleUseMyLocation`,
the only path that ever calls `DeviceLocationService.getCurrentLocation` — so the only
path that can ever trigger a location-permission prompt. On success it's handed to
`_handleLocationPicked` exactly like a map tap (plus an explicit
`nearbyBeachesProvider.pickLocation` call, since this pick bypasses
`LocationMapCard`'s own tap handler); on failure, a `SnackBar` reports why and the
previous pick stays. Whenever `_handleLocationPicked` receives the bare coordinate
label (a plain map tap or a device-location pick — a place-search result always
carries a real name already), it also kicks off `ReverseGeocodingService.resolveName`
in the background: on success (and only if no newer pick has superseded it, via a
request-token guard) the header/map-card name is upgraded from coordinates to the
resolved city name and re-persisted; on failure, the coordinate label stands as the
permanent name for that pick. `resolveName` itself checks `ReverseGeocodeCache` before
ever calling the real `geocoding` plugin, so picking the same area again is free.

## External APIs

- **Open-Meteo Marine API** (`marine-api.open-meteo.com/v1/marine`) — single-location
  sea condition data including ocean current speed/direction (`MarineApiService`,
  Home screen) and a batched multi-location variant (`MarineBatchService`,
  nearby-beaches results). Issue #273 widened `MarineApiService`'s request to
  `forecast_days=14`, so `SeaCondition.hourly` and the new `SeaCondition.dailyForecast`
  (daily max wave height, feeding the 7-14 day outlook) both span up to 14 days.
- **Open-Meteo Forecast API** (`api.open-meteo.com/v1/forecast`) — current/hourly/daily
  temperature, wind (plus gusts), cloud cover, pressure, UV index and rain chance, used
  by `WeatherApiService`. Also widened to `forecast_days=14` (#273), so
  `WeatherCondition.hourly`/`dailyForecast` likewise span up to 14 days; near-term-only
  features cap back to the next ~24 hours themselves (see `HomeScreen` above).
- **Open-Meteo Geocoding API** (`geocoding-api.open-meteo.com/v1/search`) — free,
  keyless place-name search, used by `GeocodingService`.
- **Overpass API** (OpenStreetMap data, across four public mirrors tried with hedged
  requests) — queried by `OverpassService` with `buildNearbyBeachesQuery`'s query, for
  beaches and nearby amenities around a picked point.
- **OpenStreetMap tiles** (`tile.openstreetmap.org`) — used by `flutter_map` in
  `HomeScreen`'s `LocationMapCard`; credited via the `OsmAttribution` widget as
  required by OSM's ODbL license.
- **EMODnet Bathymetry WMS** (`ows.emodnet-bathymetry.eu/wms`, `GetFeatureInfo` on the
  `emodnet:mean` layer) — nearshore depth samples for the water-depth tile
  (#216/#217), queried by `BathymetryService`, cached 90 days by `DepthCache`.
  Credited on the depth detail screen.
- **Platform location services** (via the `geolocator` plugin) and **platform
  reverse geocoder** (via the `geocoding` plugin — Apple's `CLGeocoder` on iOS, Google
  Play Services' geocoder on Android, no API key for either) — issue #254's device
  position and city name, behind `DeviceLocationService`/`ReverseGeocodingService`.
  Both only ever run in response to the explicit "Use my location" action or a map
  tap; resolved names are cached 30 days by `ReverseGeocodeCache`.
- **Platform background task scheduling** (via the `workmanager` plugin, **Android
  only**) — issue #359's periodic "conditions turned favorable" background check,
  registered/cancelled by `SchedulingConditionAlertDispatcher`/
  `buildBackgroundScheduler` as the "Alerts" toggle flips.

## Tests

- `flutter test` — unit tests for models (`test/data/models/`, including
  `depth_profile_test.dart`/`beach_amenity_test.dart`/`measured_nearshore_depth_test.dart`
  (#390, `MeasuredNearshoreDepth.tryParse`'s valid/invalid cases)), mappers, services
  (`test/data/services/`, including `bathymetry_service_test.dart`/
  `depth_cache_test.dart`/`device_location_service_test.dart`/
  `reverse_geocode_cache_test.dart`/`reverse_geocoding_service_test.dart`, #254,
  `measured_depth_repository_test.dart` (#390, `load`/`findFor`'s radius matching and
  malformed-asset fallback) —
  faked via `test/helpers/fake_location.dart`'s `FakeDeviceLocationSource`/
  `FakePlacemarkLookup`, never touching real GPS hardware or a real platform
  geocoder channel), repositories (`test/data/`, including
  `notification_service_test.dart`'s fake `LocalNotificationsPlugin`),
  `measured_depths_asset_test.dart` (#390, guards the shipped
  `assets/measured_depths.json` itself: every entry parses via
  `MeasuredNearshoreDepth.tryParse` and no two entries describe the same spot twice —
  an invalid entry would otherwise be silently dropped at runtime), pure logic
  (`test/logic/`, including `swim_suitability_test.dart`,
  `condition_alert_service_test.dart`, `forecast_alerts_test.dart` (covering
  `buildForecastAlerts`'s daylight filter, `buildNextHourNote`, #229, and the #252
  day-prefixed message wording — including a DST-boundary case and a straddling-
  midnight window), `pressure_trend_test.dart`, `wave_shore_relation_test.dart`,
  `beach_gear_advisor_test.dart`, `unit_preferences_test.dart`, `uv_band_test.dart`,
  `rain_windows_test.dart`, `transect_test.dart`, `shallow_entry_test.dart`,
  `shallow_entry_status_test.dart`, `shallow_entry_verdict_test.dart` (#256),
  `wind_status_test.dart`, `rain_status_test.dart`, `chart_axis_test.dart`,
  `daily_outlook_test.dart` (#273), `swim_safety_disclaimer_test.dart` (#271),
  `nearshore_depth_estimate_test.dart` (#392, every `NearshoreDepthEstimate.from`
  branch and `rangeText`'s rounding)),
  `background_alert_task_test.dart` (#359, covering `runBackgroundAlertCheck`'s
  alert/no-op/failure paths and `WorkmanagerBackgroundScheduler`'s
  `registerPeriodic`/`cancel` calls via a mocktail-faked `Workmanager`),
  provider tests (`test/logic/providers/`, including
  `NearbyBeachesProvider`/`PlaceSearchProvider`/`FavoritesProvider`/
  `UnitPreferencesProvider`/`MarineProvider`/`WeatherProvider`/
  `ConditionAlertDispatcher`/`DepthProvider` —
  `condition_alert_dispatcher_test.dart` includes coverage of `stop()` (#281), and
  `depth_provider_test.dart` includes coverage of disposing while a fetch is in
  flight (#296, mirroring `MarineProvider`'s own)),
  widget tests for every presentational widget (including
  `depth_profile_chart_test.dart`, `depth_cross_section_test.dart` (#256),
  `stat_tile_group_test.dart` (#251), `daily_outlook_list_test.dart` (#273),
  `measured_nearshore_depth_card_test.dart` and `nearshore_estimate_card_test.dart`
  (#390/#392)) and
  for `SearchScreen`, `CompareBeachesScreen` (#274) and all eight metric detail
  screens (`test/presentation/`, including `test/presentation/screens/detail/`, e.g.
  `depth_detail_screen_test.dart`), plus `test/widget_test.dart` rendering
  `HomeScreen` with a fake tile provider, and
  `test/tools/test_summary_test.dart` (the CI test-summary tool itself, below). API/
  service tests fake `http.Client` so none hit the network. Shared fixtures/fakes/
  builders live in `test/helpers/` (see `docs/testing.md` for the full conventions:
  layout, naming, `mocktail` usage, and which edge cases are mandatory).
- `flutter test integration_test` — `integration_test/app_test.dart` boots the real
  `MarineApp` widget tree with a fake tile provider and a fixture `http.Client`
  (covering Overpass and the marine batch endpoint) and checks: the app boots with
  `MarineProvider` clean; Home-to-Search navigation (map card overflow → "Beaches" →
  `SearchScreen`, back chevron → `HomeScreen`); the full nearby-beaches flow (pick on
  boot → real `BeachResultCard` fields from the fixture data); the pick-a-location flow
  (map tap changes the data shown and survives a simulated restart); the map card's own
  search-icon flow; the search-to-map flow (#214: tapping a beach card in Search
  returns to Home with it selected/highlighted); the water-depth flow (#217: picking
  a beach fetches its nearshore profile and the detail screen shows it); the forecast
  daylight-filter/next-hour-note flow (#229); the "Use my location" flow (#254: never
  prompts for permission on launch, selects the device position via a faked
  `DeviceLocationService` exactly like a map pick, shows its reverse-geocoded name via
  a faked `ReverseGeocodingService`, and reuses the cached name on a repeat pick; a
  separate test covers the permission-denied SnackBar); and a detail-flow test per
  metric (tap a stat tile → its detail screen → back). CI runs this on Linux under a
  virtual display: `xvfb-run -a flutter test integration_test -d linux --reporter
  expanded`.
- `tools/run_tests.sh` (used by both CI and local development) runs `flutter test
  --coverage --concurrency=4 --reporter json` and pipes it through
  `tools/test_summary.dart`
  (parsing/rendering logic in `tools/test_summary_lib.dart`), which prints one `Test
  summary: SUCCESS/FAILURE` line per module (a depth-two directory under `test/`) with
  failure details, and writes `build/reports/junit.xml` (JUnit XML) and
  `build/reports/summary.md`. `tools/check_coverage.sh` then parses
  `coverage/lcov.info` and fails if total line coverage drops below the baseline in
  `tools/coverage_baseline.txt`. CI (`analyze-and-test` job) runs both, uploads the
  reports/coverage as workflow artifacts, and appends the summary to the job's step
  summary.
- A checkstyle CI step runs `dart format --set-exit-if-changed` and a stricter
  `analysis_options.yaml` lint set as a gate on every pull request, alongside
  `flutter analyze`/`flutter test`/the integration test run.
- The `functional-verify` GitHub Actions workflow (each pull request's acceptance
  criteria as an additional automated check) is currently paused — defined but not
  run on pull requests — to reduce token usage.
