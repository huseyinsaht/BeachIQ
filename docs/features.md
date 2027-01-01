# Features

## Today

**Home screen** — a live dashboard for a **selected location** (wherever the user last
picked on the map or by search; Çeşme, İzmir is only the first-run default, and the
pick survives an app restart), laid out map-first: an interactive map fills the whole
screen, with the location's details living in a sheet dragged up from the bottom.

- A full-screen interactive map behind everything else: tap anywhere to re-center on
  that location, a 20km search-radius circle, nearby beaches drawn as gold outlines
  (from live OpenStreetMap data), and — once zoomed in — colored pins for nearby
  toilets, showers, changing rooms, parking, cafés and beach clubs, with a toggleable
  legend and a tap-for-details card. Floating "my location" and zoom in/zoom out
  buttons sit on the map's right edge.
- A search field floats at the top of the screen at all times (rather than needing to
  be opened first): typing searches real places by name; picking a result re-centers
  everything exactly as a map tap would. Its trailing button opens an overflow menu —
  "Beaches" (the Search screen), "Compare beaches", "Use my location", and, when
  available, "Units" and "Alerts". Tapping a beach card in the Search screen returns
  to Home with that beach selected: the map re-centers on it and highlights it with a
  distinct white border among the gold outlines.
- The location's details live in a sheet that can be dragged up from the bottom of the
  screen. Collapsed (its resting state), it shows the place name and current
  temperature, the smart suggestion pill, at most one heads-up note (see below), and
  the Sea stat tiles (wave height, water temperature, water depth), with a "swipe up
  for all details" hint. Dragged up, it expands to also show the condition
  description and daily high/low, the selected beach's info row (when one is picked),
  the Current and Air stat tiles, the scrollable hourly forecast row, and a "Forecast
  and 7-14 day outlook" row.
- A faint, decorative cloud texture behind everything.
- "Use my location": an opt-in device-location pick, available both from the overflow
  menu and its own floating button — the only action that can ever show a
  location-permission prompt (never on app launch). A successful pick is treated
  exactly like a map tap, and its coarse (city-level) position is reverse-geocoded in
  the background to a short place name (e.g. "Çeşme, İzmir") once available, replacing
  the coordinate label shown while that lookup is in flight; a failure (permission
  denied, location services off, or any other device error) keeps the previous
  location and shows a brief message instead of guessing a position. On the web build,
  reverse geocoding isn't available at all, so a location pick there always shows plain
  coordinates instead of a resolved place name.
- The sheet's title is always the selected location's own real place name (not a
  generic "My Location" label) — the exact text a reverse-geocoded pick, a place
  search result, or a picked beach resolved to, or plain coordinates for a bare map
  tap with no resolved name yet; a coordinates line underneath only appears when it
  adds information the title doesn't already show.
- A "smart suggestion" pill giving a one-line swim verdict (good/caution/poor), colored
  green/orange/red-orange to match, from wave height, wind speed, rain chance and the
  current weather (a thunderstorm or snow/freezing rain is "poor"; rain, drizzle, fog
  is "caution"; an overcast sky is "caution" when the air is also cool) — though the
  wave-height input is only filled in after a pull-to-refresh or a fresh location pick
  (see `docs/architecture.md` § State flow), and without it "good" is never shown
  ("No sea data — check local flags." instead, even with calm wind and dry weather).
  An info icon on the pill opens a short disclaimer ("A guide, not a guarantee")
  making clear the suggestion is a model estimate from forecast data, not a safety
  guarantee, and that local flags and lifeguard instructions always take precedence.
  Picking a point with no beach nearby (inland or far out at sea) shows "Far from the
  coast — pick a beach." instead, and the Sea tiles read "No data", while the weather
  stays.
- At most one heads-up note shown on Home itself: a "Next hour" note flagging an
  imminent change (wind, waves, incoming current, clouds, rain) in the next hour,
  shown even after sunset. Tapping it — or the sheet's "Forecast and 7-14 day outlook"
  row — opens a dedicated Forecast screen with the full list of upcoming warnings for
  the day (colored by severity and sorted most-severe first, restricted to daylight
  hours at the selected location, "No alerts" when there's nothing to flag; a warning
  whose window falls on a later calendar day, e.g. an evening session with only
  tomorrow's transition left, says so in plain words — "tomorrow", a weekday name —
  instead of a bare hour that could read as already past) and the 7-14 day outlook
  (one row per day with the same good/caution/poor swim verdict as the suggestion
  pill, plus that day's high/low temperature).
- A real notification when conditions turn favorable: if the swim verdict for the
  selected location flips from caution/poor/unknown to good, a local notification is
  shown (after a one-time permission prompt) — both while the app is running, and on
  Android, via a periodic background check every 15 minutes while it isn't open
  (issue #359; iOS/web/desktop stay foreground-only for now). An "Alerts" switch in
  the overflow menu turns this on or off (issue #267), registering/cancelling the
  background check as it's flipped.
- A grid of nine equally-sized stat tiles, once marine data has loaded, grouped under
  three labels:
  - **Sea** — wave height, water temperature, water depth. Always visible, even with
    the sheet at its resting (collapsed) size.
  - **Current** — current speed, current direction, wave direction. When the nearest
    beach's shoreline can be derived from OpenStreetMap data, the current-direction
    tile also says whether the water is moving toward, away from, or along the
    shore, with a visible warning when it's moving away (drift-out/rip-current risk).
    Visible once the sheet is dragged up.
  - **Air** — wind speed, rain chance, UV index. Also only visible once the sheet is
    dragged up.

  Wind speed, rain chance and water depth each show a short colored status word
  (e.g. "Calm", "High", "Gentle") alongside their value. A candidate Pro feature,
  built ungated for now (no entitlement system exists yet).
- **Every stat tile except wave direction opens its own detail screen**: a min/max/now
  summary and metric-specific context, most with an hourly chart (a value scale and
  time-of-day labels on its axes) — UV index's five colored risk bands and a
  protection hint; Wind's speed-and-gusts chart with calm/moderate/strong thresholds;
  Rain chance's plain-language "likely between X and Y" summary; Wave height's period
  and direction alongside the swim thresholds; Water temperature's four comfort bands
  and hint; Ocean current's per-hour direction strip and a drift-out warning banner
  when the current is heading out to sea. Water depth's detail screen has no hourly
  chart — instead, the beach's ground surface when known (sand/pebbles/gravel/rock,
  from OpenStreetMap), then either a real on-site "MEASURED" reading of the first ~10 m
  from the water's edge for the handful of beaches someone has actually measured, or,
  failing that, a clearly labelled "ESTIMATE" for sandy beaches derived from that
  surface and the offshore depth data (a conservative range, or a "may be waist-deep or
  more" warning when the range reaches that depth; pebble/gravel/rock beaches get a
  qualitative "usually steeper" warning instead, no numbers) — never shown together,
  never invented for an unknown surface, and always paired with a caveat that it isn't
  a safety guarantee. Below that: a bold plain-language verdict for non-swimmers (e.g.
  "Gets deep fairly quickly. Non-swimmers should stay close to shore."), a human-scale
  side-view cross-section graphic (water tinted by depth band, a dashed seabed line,
  and a couple of standing-person silhouettes for scale), a distance-vs-depth profile
  chart showing roughly how far out the water stays comfortably shallow before the
  seabed drops away (gentle/moderate/steep), plus lifeguard presence, current wave
  height and a drift-out warning as context — all from a coarse, approximate offshore
  depth dataset, never a safety guarantee beyond the first ~10 m measured/estimated
  block above.
- When a beach picked from Search is shown in the expanded sheet, its info row also
  includes a one-line depth/non-swimmer summary (the same plain-language verdict as
  the water depth detail screen, e.g. "Gets deep fairly quickly. Non-swimmers should
  stay close to shore."), with a second line giving the stand-up distance when it's
  known, or "Depth: checking…"/"Depth: no data" while that's still loading/unavailable
  — never a guessed verdict. Tapping it opens the same water-depth detail screen as
  the Sea group's water depth tile, so the two can never disagree.
- Pull-to-refresh re-fetches weather and marine data for the currently selected
  location.
- A metric/imperial unit toggle (via the overflow menu), persisted across restarts.

**Search screen** — real nearby beaches, not a placeholder list:

- Beaches near the picked location (from OpenStreetMap via the Overpass API), each
  shown as a result card with name, area, wave height, water temperature, entry fee
  (free/paid/unknown), ground surface (sand/pebbles/gravel/rock, from OpenStreetMap),
  shoes/slippers advice, and nearby car park/beach club/café — any field the data
  source has no answer for is shown as "No data"/"Unknown" rather than invented.
- A "Places" section: typing searches real places by name anywhere (via Open-Meteo's
  geocoding API), not just the current results; picking one re-centers the map and
  beach list on it.
- A name/city text filter over the beach results.
- Favorite beaches: a heart toggle on each result and a header star button to show
  favorites only, persisted across restarts.
- The same metric/imperial toggle as Home, and pull-to-refresh.
- Beach results are cached on-device (by map grid cell) so repeat visits to the same
  area don't always re-query Overpass, and fall back to a static placeholder list if
  offline with nothing cached.

**Compare beaches** — from Home's overflow menu, pick 2-3 of the currently
fetched nearby beaches (favorites marked with a star) to compare: one card per beach,
matching the app's dark theme, with its name and city, its own swim verdict message
in the verdict's color (so a grey, cool or rough beach no longer reads like a good
one), and wave height, wind, water temperature and depth in a tile grid. A "Best
today" badge marks the one beach that is strictly best — only shown when its verdict
is good and every beach's weather has loaded. A candidate Pro feature, built ungated
for now (no entitlement system exists yet).

**Cross-cutting**

- OpenStreetMap attribution is shown on the map, as required by OSM's license.
- Screen-reader semantics (labels and, where tappable, a tap action) are present on
  several key widgets — the OSM attribution credit, `BeachResultCard`'s info lines,
  the swim suggestion pill, amenity markers, each row of the 7-14 day outlook list,
  and each hour of the Home screen's hourly forecast row — so VoiceOver/TalkBack
  users get a meaningful, combined announcement instead of silence or disconnected
  text.
- Every metric detail screen's hourly chart (wind speed, wind gusts, pressure, rain
  chance, UV index, water temperature, wave height, current speed) and the
  water-depth detail screen's seabed depth profile chart also announce a short
  description to screen readers, instead of being picture-only.

## Built, but not yet user-facing

- `BeachRepository`/`staticBeaches` (10 hardcoded Turkish beaches) still exist as the
  Search screen's fallback when no live provider is supplied (e.g. tests), but the
  shipped app always supplies one.
- The pressure tile and its detail screen (rising/steady/falling trend) are still in
  the code and tested, but no longer reachable from the Home screen — the "Sea" group
  of the stat grid shows water depth instead (see "Today" above).

## Planned

From the roadmap on `README.md`:

- Google Play launch

The core wave-height dashboard, nearby beach search, and background condition alerts
from the original roadmap are now implemented, as described above.
