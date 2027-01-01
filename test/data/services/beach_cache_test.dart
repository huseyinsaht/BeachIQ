import 'dart:convert';

import 'package:beachiq/data/models/beach.dart';
import 'package:beachiq/data/models/beach_amenity.dart';
import 'package:beachiq/data/services/beach_cache.dart';
import 'package:beachiq/data/static_beaches.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _testBeach = Beach(
  name: 'Test Beach',
  city: 'Test City',
  latitude: 36.90,
  longitude: 30.65,
);

/// A beach with every [Beach] field set to a non-default value, so a
/// round-trip through [BeachCache] that silently dropped a field would be
/// caught by [_expectSameBeaches].
final _fullyPopulatedBeach = Beach(
  name: 'Full Beach',
  city: 'Full City',
  latitude: 36.90,
  longitude: 30.65,
  surface: 'sand',
  hasLifeguard: true,
  fee: BeachFee.paid,
  hasShower: true,
  hasToilets: true,
  hasChangingRoom: true,
  hasParking: true,
  hasCafe: true,
  hasBeachResort: true,
  geometry: [const LatLng(36.90, 30.65), const LatLng(36.91, 30.66)],
  amenities: [
    const BeachAmenity(
      kind: AmenityKind.shower,
      position: LatLng(36.901, 30.651),
      name: 'Beach Shower',
    ),
    const BeachAmenity(
      kind: AmenityKind.lifeguard,
      position: LatLng(36.902, 30.652),
    ),
  ],
);

void _expectSameBeaches(List<Beach> actual, List<Beach> expected) {
  expect(actual.length, expected.length);
  for (var i = 0; i < actual.length; i++) {
    final a = actual[i];
    final e = expected[i];
    expect(a.name, e.name);
    expect(a.city, e.city);
    expect(a.latitude, e.latitude);
    expect(a.longitude, e.longitude);
    expect(a.surface, e.surface);
    expect(a.hasLifeguard, e.hasLifeguard);
    expect(a.fee, e.fee);
    expect(a.hasShower, e.hasShower);
    expect(a.hasToilets, e.hasToilets);
    expect(a.hasChangingRoom, e.hasChangingRoom);
    expect(a.hasParking, e.hasParking);
    expect(a.hasCafe, e.hasCafe);
    expect(a.hasBeachResort, e.hasBeachResort);
    expect(a.geometry, e.geometry);
    expect(a.amenities.length, e.amenities.length);
    for (var j = 0; j < a.amenities.length; j++) {
      expect(a.amenities[j].kind, e.amenities[j].kind);
      expect(a.amenities[j].position, e.amenities[j].position);
      expect(a.amenities[j].name, e.amenities[j].name);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  group('BeachCache.get', () {
    test(
      'write then read within TTL returns the cached value without hitting fetch',
      () async {
        final now = DateTime(2026, 1, 1);
        final cache = BeachCache(await prefs(), now: () => now);

        await cache.put(36.90, 30.65, [_testBeach]);

        final result = await cache.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async {
            fail('fetch should not be called when a fresh entry is cached');
          },
        );

        _expectSameBeaches(result.beaches, [_testBeach]);
        expect(result.isStale, isFalse);
        expect(result.isFallback, isFalse);
      },
    );

    test(
      'read after TTL expiry reports the entry as stale but still returns last known data',
      () async {
        var now = DateTime(2026, 1, 1);
        final cache = BeachCache(await prefs(), now: () => now);

        await cache.put(36.90, 30.65, [_testBeach]);

        // Advance the clock past the 7-day TTL.
        now = now.add(const Duration(days: 8));

        final result = await cache.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async {
            fail(
              'fetch should not be called; staleness is only reported, not auto-refreshed',
            );
          },
        );

        _expectSameBeaches(result.beaches, [_testBeach]);
        expect(result.isStale, isTrue);
        expect(result.isFallback, isFalse);
      },
    );

    test('given a cache entry exactly at the 7-day TTL boundary, get -> is '
        'still considered fresh', () async {
      var now = DateTime(2026, 1, 1);
      final cache = BeachCache(await prefs(), now: () => now);

      await cache.put(36.90, 30.65, [_testBeach]);

      // Exactly at the TTL: isStale checks `difference > ttl`, so this
      // must stay fresh, not stale.
      now = now.add(const Duration(days: 7));

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async {
          fail('fetch should not be called exactly at the TTL boundary');
        },
      );

      _expectSameBeaches(result.beaches, [_testBeach]);
      expect(result.isStale, isFalse);
    });

    test(
      'nothing cached and fetch failing falls back to staticBeaches within a reasonable radius',
      () async {
        final cache = BeachCache(await prefs(), now: DateTime.now);

        // Close to Konyaaltı Beach (36.8720, 30.6480) in staticBeaches.
        final result = await cache.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async => throw Exception('offline'),
        );

        expect(result.isFallback, isTrue);
        expect(result.beaches, isNotEmpty);
        expect(result.beaches.every((b) => staticBeaches.contains(b)), isTrue);
        expect(result.beaches.any((b) => b.name == 'Konyaaltı Beach'), isTrue);
      },
    );

    test(
      'caches a successful fetch so a later read within TTL does not fetch again',
      () async {
        final cache = BeachCache(await prefs(), now: DateTime.now);
        var fetchCount = 0;

        final first = await cache.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async {
            fetchCount++;
            return [_testBeach];
          },
        );
        final second = await cache.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async {
            fetchCount++;
            return [_testBeach];
          },
        );

        expect(fetchCount, 1);
        _expectSameBeaches(first.beaches, [_testBeach]);
        _expectSameBeaches(second.beaches, [_testBeach]);
      },
    );
  });

  group('BeachCache.gridKeyFor', () {
    test(
      'two picks within the same 0.25 degree grid cell resolve to the same cache key',
      () async {
        final cache = BeachCache(await prefs());

        final keyA = cache.gridKeyFor(36.70, 30.50);
        final keyB = cache.gridKeyFor(36.80, 30.60);

        expect(keyA, keyB);
      },
    );

    test(
      'picks in different grid cells resolve to different cache keys',
      () async {
        final cache = BeachCache(await prefs());

        final keyA = cache.gridKeyFor(36.70, 30.50);
        final keyB = cache.gridKeyFor(38.28, 26.37);

        expect(keyA, isNot(keyB));
      },
    );
  });

  group('BeachCache persistence', () {
    test(
      'a cached entry survives a fresh BeachCache instance backed by the same store',
      () async {
        final sharedPrefs = await prefs();
        final firstInstance = BeachCache(sharedPrefs);
        await firstInstance.put(36.90, 30.65, [_testBeach]);

        // Simulate an app restart: a brand new BeachCache wrapping the same
        // persistent SharedPreferences instance should still see the entry.
        final secondInstance = BeachCache(sharedPrefs);
        final result = await secondInstance.get(
          latitude: 36.90,
          longitude: 30.65,
          fetch: () async {
            fail('fetch should not be called; the entry should have persisted');
          },
        );

        _expectSameBeaches(result.beaches, [_testBeach]);
      },
    );

    test('given a corrupt cache entry, get -> treats it as a miss instead of '
        'throwing', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);
      await sharedPrefs.setString(key, 'not valid json {');

      var fetchCalled = false;
      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async {
          fetchCalled = true;
          return [_testBeach];
        },
      );

      expect(fetchCalled, isTrue);
      _expectSameBeaches(result.beaches, [_testBeach]);
    });

    test('given a cache entry with an unparseable fetchedAt, get -> treats it '
        'as a miss instead of throwing', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);
      await sharedPrefs.setString(
        key,
        json.encode({
          'fetchedAt': 'not-a-date',
          'beaches': [
            {
              'name': _testBeach.name,
              'city': _testBeach.city,
              'latitude': _testBeach.latitude,
              'longitude': _testBeach.longitude,
            },
          ],
        }),
      );

      var fetchCalled = false;
      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async {
          fetchCalled = true;
          return [_testBeach];
        },
      );

      expect(fetchCalled, isTrue);
      _expectSameBeaches(result.beaches, [_testBeach]);
    });
  });

  group('BeachCache.refresh', () {
    test('overwrites the cache entry with freshly fetched data', () async {
      final now = DateTime(2026, 1, 1);
      final cache = BeachCache(await prefs(), now: () => now);
      await cache.put(36.90, 30.65, [_testBeach]);

      final refreshedBeach = Beach(
        name: 'Refreshed Beach',
        city: 'Test City',
        latitude: 36.90,
        longitude: 30.65,
      );
      final refreshed = await cache.refresh(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async => [refreshedBeach],
      );

      _expectSameBeaches(refreshed, [refreshedBeach]);

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async =>
            fail('should not be called; the refreshed entry is fresh'),
      );
      _expectSameBeaches(result.beaches, [refreshedBeach]);
      expect(result.isStale, isFalse);
    });
  });

  group('BeachCache.create', () {
    test('given the default parameters, create -> returns a working cache '
        'backed by the real SharedPreferences singleton', () async {
      final cache = await BeachCache.create();

      expect(cache.ttl, const Duration(days: 7));
      expect(cache.gridSize, 0.25);
      expect(cache.fallbackRadiusKm, 100);

      var fetchCount = 0;
      Future<List<Beach>> fetch() async {
        fetchCount++;
        return [_testBeach];
      }

      final first = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: fetch,
      );
      // A second create() call reaches the same on-disk SharedPreferences
      // instance, so this still finds the entry the first call wrote.
      final second = await (await BeachCache.create()).get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: fetch,
      );

      expect(fetchCount, 1);
      _expectSameBeaches(first.beaches, [_testBeach]);
      _expectSameBeaches(second.beaches, [_testBeach]);
    });

    test('given custom ttl/gridSize/now, create -> passes them through to '
        'the cache', () async {
      final now = DateTime(2026, 1, 1);
      final cache = await BeachCache.create(
        now: () => now,
        ttl: const Duration(days: 30),
        gridSize: 0.01,
      );
      expect(cache.ttl, const Duration(days: 30));
      expect(cache.gridSize, 0.01);

      var fetchCount = 0;
      Future<List<Beach>> fetch() async {
        fetchCount++;
        return [_testBeach];
      }

      await cache.get(latitude: 36.90, longitude: 30.65, fetch: fetch);
      expect(fetchCount, 1);

      // Still within the 30-day ttl: a fresh instance over the same prefs
      // finds the cached entry without re-fetching, and reports it fresh.
      final withinTtl = await BeachCache.create(
        now: () => now.add(const Duration(days: 29)),
        ttl: const Duration(days: 30),
        gridSize: 0.01,
      );
      final withinTtlResult = await withinTtl.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: fetch,
      );
      expect(fetchCount, 1);
      expect(withinTtlResult.isStale, isFalse);

      // Past the 30-day ttl: the same entry is still returned without a
      // second fetch (stale-while-revalidate), but flagged as stale.
      final pastTtl = await BeachCache.create(
        now: () => now.add(const Duration(days: 31)),
        ttl: const Duration(days: 30),
        gridSize: 0.01,
      );
      final pastTtlResult = await pastTtl.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: fetch,
      );
      expect(fetchCount, 1);
      expect(pastTtlResult.isStale, isTrue);
    });
  });

  group('BeachCache JSON round-trip', () {
    test('every Beach field survives a cache write then read, not just '
        'name/city/lat/lon', () async {
      final cache = BeachCache(await prefs());

      await cache.put(36.90, 30.65, [_fullyPopulatedBeach]);
      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async => fail('fetch should not be called'),
      );

      _expectSameBeaches(result.beaches, [_fullyPopulatedBeach]);
    });

    test('a beach with null surface/hasLifeguard/geometry round-trips as '
        'null, not a default', () async {
      final cache = BeachCache(await prefs());
      final beach = Beach(
        name: 'No Extra Data Beach',
        city: 'Test City',
        latitude: 36.90,
        longitude: 30.65,
      );

      await cache.put(36.90, 30.65, [beach]);
      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async => fail('fetch should not be called'),
      );

      expect(result.beaches.single.surface, isNull);
      expect(result.beaches.single.hasLifeguard, isNull);
      expect(result.beaches.single.geometry, isNull);
      expect(result.beaches.single.fee, BeachFee.unknown);
    });

    test('an old cache entry written before amenities existed still loads, '
        'with an empty amenities list', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);

      // Hand-written payload matching the pre-#171 schema: no "amenities"
      // key at all, only the fields that existed before this issue.
      await sharedPrefs.setString(
        key,
        json.encode({
          'fetchedAt': DateTime.now().toIso8601String(),
          'beaches': [
            {
              'name': 'Old Schema Beach',
              'city': 'Test City',
              'latitude': 36.90,
              'longitude': 30.65,
              'surface': null,
              'hasLifeguard': null,
              'fee': 'unknown',
              'hasShower': false,
              'hasToilets': false,
              'hasChangingRoom': false,
              'hasParking': false,
              'hasCafe': false,
              'hasBeachResort': false,
              'geometry': null,
            },
          ],
        }),
      );

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async =>
            fail('fetch should not be called; this entry is not stale'),
      );

      expect(result.beaches.single.name, 'Old Schema Beach');
      expect(result.beaches.single.amenities, isEmpty);
    });

    test('a cache entry whose fee value matches no known BeachFee falls '
        'back to BeachFee.unknown instead of throwing', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);

      // Simulates a fee value from a since-removed/renamed enum constant,
      // which no longer matches any BeachFee.values entry.
      await sharedPrefs.setString(
        key,
        json.encode({
          'fetchedAt': DateTime.now().toIso8601String(),
          'beaches': [
            {
              'name': 'Stale Enum Beach',
              'city': 'Test City',
              'latitude': 36.90,
              'longitude': 30.65,
              'surface': null,
              'hasLifeguard': null,
              'fee': 'donation',
              'hasShower': false,
              'hasToilets': false,
              'hasChangingRoom': false,
              'hasParking': false,
              'hasCafe': false,
              'hasBeachResort': false,
              'geometry': null,
            },
          ],
        }),
      );

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async =>
            fail('fetch should not be called; this entry is not stale'),
      );

      expect(result.beaches.single.name, 'Stale Enum Beach');
      expect(result.beaches.single.fee, BeachFee.unknown);
    });

    test('a cache entry with an amenity whose kind matches no known '
        'AmenityKind drops that amenity instead of throwing, keeping the '
        'rest of the beach intact', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);

      // Simulates an amenity "kind" from a since-removed/renamed enum
      // constant, which no longer matches any AmenityKind.values entry.
      await sharedPrefs.setString(
        key,
        json.encode({
          'fetchedAt': DateTime.now().toIso8601String(),
          'beaches': [
            {
              'name': 'Unknown Amenity Kind Beach',
              'city': 'Test City',
              'latitude': 36.90,
              'longitude': 30.65,
              'surface': null,
              'hasLifeguard': null,
              'fee': 'unknown',
              'hasShower': false,
              'hasToilets': false,
              'hasChangingRoom': false,
              'hasParking': false,
              'hasCafe': false,
              'hasBeachResort': false,
              'geometry': null,
              'amenities': [
                {
                  'kind': 'lighthouse',
                  'latitude': 36.901,
                  'longitude': 30.651,
                  'name': null,
                },
                {
                  'kind': 'shower',
                  'latitude': 36.902,
                  'longitude': 30.652,
                  'name': null,
                },
              ],
            },
          ],
        }),
      );

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async =>
            fail('fetch should not be called; this entry is not stale'),
      );

      expect(result.beaches.single.name, 'Unknown Amenity Kind Beach');
      expect(result.beaches.single.amenities.length, 1);
      expect(result.beaches.single.amenities.single.kind, AmenityKind.shower);
    });

    test('a cache entry with an amenity whose latitude/longitude is not a '
        'number drops that amenity instead of throwing, keeping the rest of '
        'the beach intact', () async {
      final sharedPrefs = await prefs();
      final cache = BeachCache(sharedPrefs);
      final key = cache.gridKeyFor(36.90, 30.65);

      await sharedPrefs.setString(
        key,
        json.encode({
          'fetchedAt': DateTime.now().toIso8601String(),
          'beaches': [
            {
              'name': 'Bad Amenity Coordinates Beach',
              'city': 'Test City',
              'latitude': 36.90,
              'longitude': 30.65,
              'surface': null,
              'hasLifeguard': null,
              'fee': 'unknown',
              'hasShower': false,
              'hasToilets': false,
              'hasChangingRoom': false,
              'hasParking': false,
              'hasCafe': false,
              'hasBeachResort': false,
              'geometry': null,
              'amenities': [
                {
                  'kind': 'shower',
                  'latitude': 'not-a-number',
                  'longitude': 30.651,
                  'name': null,
                },
                {
                  'kind': 'toilets',
                  'latitude': 36.902,
                  'longitude': 30.652,
                  'name': null,
                },
              ],
            },
          ],
        }),
      );

      final result = await cache.get(
        latitude: 36.90,
        longitude: 30.65,
        fetch: () async =>
            fail('fetch should not be called; this entry is not stale'),
      );

      expect(result.beaches.single.name, 'Bad Amenity Coordinates Beach');
      expect(result.beaches.single.amenities.length, 1);
      expect(result.beaches.single.amenities.single.kind, AmenityKind.toilets);
    });
  });
}
