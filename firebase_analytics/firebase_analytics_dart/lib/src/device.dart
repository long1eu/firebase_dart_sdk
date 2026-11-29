import 'package:meta/meta.dart';

import 'device_stub.dart'
    if (dart.library.io) 'device_io.dart'
    if (dart.library.js_interop) 'device_web.dart';

/// The `device` block of a request: what Google Analytics reports in its Tech reports.
///
/// The client sends none unless one is passed to the `FirebaseAnalytics` constructor. The reference calls
/// every field optional, but the validation server in strict mode refused a block without `model` and
/// `browser` (measured on 2026-11-28), and what the production
/// endpoint does with such a block is not documented. Pass one only when you can fill it. A null field is
/// not sent. [AnalyticsDevice.detect] gives what the platform tells a Dart program, to start from.
// Source: docs/analytics_protocol.md, section 7.
@immutable
class AnalyticsDevice {
  /// A device block with the given fields.
  const AnalyticsDevice({
    this.category,
    this.language,
    this.screenResolution,
    this.operatingSystem,
    this.operatingSystemVersion,
    this.model,
    this.brand,
    this.browser,
    this.browserVersion,
  });

  /// What the platform tells a Dart program. On the VM: the operating system and its version, the language
  /// of the locale, and the category (`desktop` on Windows, macOS and Linux, `mobile` on Android and iOS). In
  /// a browser: the language and the screen resolution.
  factory AnalyticsDevice.detect() => detectDevice();

  /// `desktop`, `tablet`, `mobile` or `smart TV`.
  final String? category;

  /// The language, ISO 639-1 with an optional region: `en` or `en-US`.
  final String? language;

  /// The screen size as `WIDTHxHEIGHT`, for example `1920x1080`.
  final String? screenResolution;

  /// The operating system: `Windows`, `MacOS`, `Linux`, `Android`, `iOS`.
  final String? operatingSystem;

  /// The version of the operating system, for example `14.1`.
  final String? operatingSystemVersion;

  /// The model of the device.
  final String? model;

  /// The brand of the device.
  final String? brand;

  /// The browser, for example `Chrome`.
  final String? browser;

  /// The version of the browser.
  final String? browserVersion;

  /// A copy with the given fields replaced. A null argument keeps the field; it cannot clear one.
  AnalyticsDevice copyWith({
    String? category,
    String? language,
    String? screenResolution,
    String? operatingSystem,
    String? operatingSystemVersion,
    String? model,
    String? brand,
    String? browser,
    String? browserVersion,
  }) => AnalyticsDevice(
    category: category ?? this.category,
    language: language ?? this.language,
    screenResolution: screenResolution ?? this.screenResolution,
    operatingSystem: operatingSystem ?? this.operatingSystem,
    operatingSystemVersion:
        operatingSystemVersion ?? this.operatingSystemVersion,
    model: model ?? this.model,
    brand: brand ?? this.brand,
    browser: browser ?? this.browser,
    browserVersion: browserVersion ?? this.browserVersion,
  );

  /// A copy with the non-null fields of [other] replacing these.
  AnalyticsDevice merge(AnalyticsDevice other) => AnalyticsDevice(
    category: other.category ?? category,
    language: other.language ?? language,
    screenResolution: other.screenResolution ?? screenResolution,
    operatingSystem: other.operatingSystem ?? operatingSystem,
    operatingSystemVersion:
        other.operatingSystemVersion ?? operatingSystemVersion,
    model: other.model ?? model,
    brand: other.brand ?? brand,
    browser: other.browser ?? browser,
    browserVersion: other.browserVersion ?? browserVersion,
  );

  /// The `device` field of a request, or null when no field is set.
  @internal
  Map<String, String>? toRequest() {
    final Map<String, String> out = <String, String>{
      'category': ?_clean(category),
      'language': ?_clean(language),
      'screen_resolution': ?_clean(screenResolution),
      'operating_system': ?_clean(operatingSystem),
      'operating_system_version': ?_clean(operatingSystemVersion),
      'model': ?_clean(model),
      'brand': ?_clean(brand),
      'browser': ?_clean(browser),
      'browser_version': ?_clean(browserVersion),
    };
    return out.isEmpty ? null : out;
  }

  @override
  bool operator ==(Object other) =>
      other is AnalyticsDevice &&
      other.category == category &&
      other.language == language &&
      other.screenResolution == screenResolution &&
      other.operatingSystem == operatingSystem &&
      other.operatingSystemVersion == operatingSystemVersion &&
      other.model == model &&
      other.brand == brand &&
      other.browser == browser &&
      other.browserVersion == browserVersion;

  @override
  int get hashCode => Object.hash(
    category,
    language,
    screenResolution,
    operatingSystem,
    operatingSystemVersion,
    model,
    brand,
    browser,
    browserVersion,
  );

  @override
  String toString() => 'AnalyticsDevice(${toRequest() ?? <String, String>{}})';
}

/// The `user_location` block: where Google Analytics reports the user to be.
///
/// The client never guesses a location. Without this block Google Analytics reports what it derives, if
/// anything, and the property's granular location settings apply either way.
@immutable
class AnalyticsUserLocation {
  /// A location; Google recommends [countryId] and [regionId] at a minimum.
  const AnalyticsUserLocation({
    this.city,
    this.regionId,
    this.countryId,
    this.subcontinentId,
    this.continentId,
  });

  /// The city's name. For a city in the US, also set [countryId] and [regionId].
  final String? city;

  /// The country and subdivision, ISO 3166-2: `US-CA`, `GB-LND`.
  final String? regionId;

  /// The country, ISO 3166-1 alpha-2: `US`, `FR`.
  final String? countryId;

  /// The subcontinent, UN M49: `021`.
  final String? subcontinentId;

  /// The continent, UN M49: `019`.
  final String? continentId;

  /// A copy with the given fields replaced. A null argument keeps the field; it cannot clear one.
  AnalyticsUserLocation copyWith({
    String? city,
    String? regionId,
    String? countryId,
    String? subcontinentId,
    String? continentId,
  }) => AnalyticsUserLocation(
    city: city ?? this.city,
    regionId: regionId ?? this.regionId,
    countryId: countryId ?? this.countryId,
    subcontinentId: subcontinentId ?? this.subcontinentId,
    continentId: continentId ?? this.continentId,
  );

  /// The `user_location` field of a request, or null when no field is set.
  @internal
  Map<String, String>? toRequest() {
    final Map<String, String> out = <String, String>{
      'city': ?_clean(city),
      'region_id': ?_clean(regionId),
      'country_id': ?_clean(countryId),
      'subcontinent_id': ?_clean(subcontinentId),
      'continent_id': ?_clean(continentId),
    };
    return out.isEmpty ? null : out;
  }

  @override
  bool operator ==(Object other) =>
      other is AnalyticsUserLocation &&
      other.city == city &&
      other.regionId == regionId &&
      other.countryId == countryId &&
      other.subcontinentId == subcontinentId &&
      other.continentId == continentId;

  @override
  int get hashCode =>
      Object.hash(city, regionId, countryId, subcontinentId, continentId);

  @override
  String toString() =>
      'AnalyticsUserLocation(${toRequest() ?? <String, String>{}})';
}

/// A field as sent: trimmed, without control characters, at most 100 characters; null when empty.
String? _clean(String? value) {
  if (value == null) {
    return null;
  }
  final String clean = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
  if (clean.isEmpty) {
    return null;
  }
  return clean.length <= 100 ? clean : clean.substring(0, 100);
}

/// The `language` of a locale name such as `en_US.UTF-8`, `de-DE` or `fr`: `en-US`, `de-DE`, `fr`; null when
/// the name has no ISO 639-1 language.
@internal
String? languageOf(String locale) {
  final RegExpMatch? match = RegExp(
    r'^([A-Za-z]{2})(?:[_-]([A-Za-z]{2}))?(?![A-Za-z])',
  ).firstMatch(locale);
  if (match == null) {
    return null;
  }
  final String language = match.group(1)!.toLowerCase();
  final String? region = match.group(2);
  return region == null ? language : '$language-${region.toUpperCase()}';
}
