import 'dart:async';
import 'dart:math';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'client_identity.dart';
import 'consent.dart';
import 'device.dart';
import 'gtag_encoder.dart';
import 'loopback.dart';
import 'state.dart';
import 'warning.dart';

part 'sender.dart';

/// Where events are collected: Google's global endpoint, or the one that collects in the EU
/// (`region1.google-analytics.com`). It is a setting of [AnalyticsTransport.direct] and
/// [AnalyticsTransport.gtag]; a relay chooses for itself.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or wildcard) branch.
enum AnalyticsRegion {
  /// `www.google-analytics.com`.
  global('www.google-analytics.com'),

  /// `region1.google-analytics.com`, for data collected in the EU.
  eu('region1.google-analytics.com');

  const AnalyticsRegion(this.host);

  /// The host of the collection endpoint.
  final String host;
}

/// How events reach Google Analytics.
///
/// Every Measurement Protocol request needs an API secret of the GA4 data stream, which Google says to keep
/// private. A program that runs on the user's machine cannot keep it: anyone can extract it from the binary
/// and send fake events into the property. So there are three transports:
///
/// - [AnalyticsTransport.gtag] (apps in users' hands; experimental): events go to Google over the undocumented
///   protocol of gtag.js, which needs no secret.
/// - [AnalyticsTransport.relay] (for who wants App Check or sign-in in front): events go to a server you run,
///   which checks the request, adds the secret and forwards the body to Google.
/// - [AnalyticsTransport.direct] (servers): events go to Google with the secret.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class AnalyticsTransport {
  const AnalyticsTransport._();

  /// Sends each request to your server at [endpoint], without an API secret.
  ///
  /// The request is a `POST` of the Measurement Protocol JSON body to [endpoint] with the query parameter
  /// `measurement_id` added. It carries the header `X-Firebase-GMPID` (the app id), the App Check token of
  /// `app.appCheckProvider` in `X-Firebase-AppCheck` when the app has one, and the ID token of the signed-in
  /// user of `app.authProvider` (or of the `authProvider` given to the client) as `Authorization: Bearer <token>` when someone is signed in. An event goes
  /// with the token of the user whose uid string it was logged under, so the uid strings of the provider must
  /// be unique within the client's store: with Identity Platform tenants, or a provider that is not this
  /// project's Firebase Auth, they may not be, and a relay then sees one account's events under another's
  /// token. The relay
  /// checks the tokens, adds `api_secret` and forwards the body unchanged to
  /// `https://www.google-analytics.com/mp/collect`. A 2xx answer means delivered; 401, 403, 408, 429 and
  /// 5xx keep the events queued for a later attempt; any other answer drops the request.
  ///
  /// [endpoint] must be `https`, or `http` to a loopback host (`localhost`, `127.x.x.x`, `::1`) for local
  /// development; otherwise this throws an [ArgumentError]. Tokens never travel in clear text to anybody
  /// else.
  factory AnalyticsTransport.relay(Uri endpoint) = RelayTransport._;

  /// Sends each request straight to Google with [apiSecret], the Measurement Protocol API secret of the
  /// stream (Admin > Data streams > the stream > Measurement Protocol API secrets), to the collection
  /// endpoint of [region].
  ///
  /// The secret ends up in the program. Use this only on a server; in an app in users' hands,
  /// use [AnalyticsTransport.gtag] (experimental). The secret never appears in exceptions, warnings or
  /// [toString]. No auth or App Check token is sent to Google.
  factory AnalyticsTransport.direct({
    required String apiSecret,
    AnalyticsRegion region = AnalyticsRegion.global,
  }) => DirectTransport._(apiSecret: apiSecret, region: region);

  /// **Experimental.** Sends events the way gtag.js does from a web page: a `POST` to `/g/collect` on the
  /// collection endpoint of [region], with the public [measurementId] and no API secret, so an app needs
  /// neither a relay nor a secret.
  ///
  /// What it costs:
  ///
  /// - **Not documented.** `/g/collect` is the protocol of gtag.js, which Google does not document and can
  ///   change at any time without notice. The encoding follows one capture of gtag.js traffic. A change
  ///   shows as missing data, not as an error: the endpoint answers 2xx to almost anything.
  /// - **Web traffic.** As with the other transports, the events land in a web stream and show as web
  ///   traffic, not as an app.
  /// - **Terms.** Whether a program other than a browser may send this traffic under the Google Analytics
  ///   terms is for you to judge.
  /// - **No validation server.** The client checks events against the Measurement Protocol's limits, as
  ///   for the other transports; nothing on Google's side checks this encoding.
  ///
  /// The queue, the batching, the retries and the stores are those of the other transports; only the
  /// encoding and the endpoint differ. The answers are read as for [AnalyticsTransport.direct]: 2xx is
  /// delivered; 401, 403, 408, 429 and 5xx keep the events for a later attempt; any other answer drops the
  /// request. No auth or App Check token is sent to Google.
  ///
  /// [measurementId] must be the `G-…` id the client sends to; `FirebaseAnalytics` throws an
  /// [ArgumentError] when its own `measurementId` is a different one. This throws an [ArgumentError] when
  /// [measurementId] is not a `G-` id.
  ///
  /// Each event carries `ep.origin=firebase`, as from the Firebase JavaScript SDK, which configures gtag.js
  /// with `origin: 'firebase'`. [firebaseInstallationId], when given, answers the Firebase installation id
  /// (FID) of the app, sent as `_fid` with each request, where the JavaScript SDK sends the FID of its
  /// `firebase_id`; pass the FID that Remote Config fetches with, so that A/B Testing can join the two. It is
  /// asked before each request until it answers an id; a request goes without `_fid` while it answers null,
  /// throws, takes longer than 10 seconds or answers something that is not a FID.
  @experimental
  factory AnalyticsTransport.gtag({
    required String measurementId,
    AnalyticsRegion region = AnalyticsRegion.global,
    Future<String?> Function()? firebaseInstallationId,
  }) => GtagTransport._(
    measurementId: measurementId,
    region: region,
    firebaseInstallationId: firebaseInstallationId,
  );
}

/// The transport of [AnalyticsTransport.relay].
final class RelayTransport extends AnalyticsTransport {
  RelayTransport._(this.endpoint) : super._() {
    final bool secure = endpoint.scheme == 'https';
    final bool local =
        endpoint.scheme == 'http' && isLoopbackHost(endpoint.host);
    if (!secure && !local) {
      throw ArgumentError.value(
        '${endpoint.scheme}://${endpoint.host}',
        'endpoint',
        'A relay must use https, or http to a loopback host',
      );
    }
    if (endpoint.userInfo.isNotEmpty || endpoint.hasFragment) {
      throw ArgumentError(
        'A relay endpoint cannot carry user info or a fragment.',
        'endpoint',
      );
    }
  }

  /// The URL of the relay.
  final Uri endpoint;

  @override
  String toString() =>
      'AnalyticsTransport.relay(${endpoint.scheme}://${endpoint.authority}${endpoint.path})';
}

/// The transport of [AnalyticsTransport.direct]. Its secret is private to the library that sends the requests,
/// so it is not readable from outside it, let alone from outside the package.
final class DirectTransport extends AnalyticsTransport {
  DirectTransport._({required String apiSecret, required this.region})
    : _apiSecret = apiSecret,
      super._() {
    if (_apiSecret.isEmpty || _apiSecret.contains(RegExp(r'[\s\x00-\x1f]'))) {
      throw ArgumentError(
        'The API secret must be a non-empty string without spaces.',
        'apiSecret',
      );
    }
  }

  /// The collection endpoint the requests go to.
  final AnalyticsRegion region;

  final String _apiSecret;

  @override
  String toString() =>
      'AnalyticsTransport.direct(apiSecret: <hidden>, region: ${region.name})';
}

/// The transport of [AnalyticsTransport.gtag]. **Experimental**; see there.
@experimental
final class GtagTransport extends AnalyticsTransport {
  GtagTransport._({
    required this.measurementId,
    required this.region,
    this.firebaseInstallationId,
  }) : super._() {
    if (!measurementIdPattern.hasMatch(measurementId)) {
      throw ArgumentError.value(
        measurementId,
        'measurementId',
        'Must be the Measurement ID of a GA4 web data stream (G- followed by letters and digits)',
      );
    }
  }

  /// The Measurement ID of the GA4 web data stream the events go to.
  final String measurementId;

  /// The collection endpoint the requests go to.
  final AnalyticsRegion region;

  /// Answers the Firebase installation id sent as `_fid`; none is sent when null.
  final Future<String?> Function()? firebaseInstallationId;

  @override
  String toString() =>
      'AnalyticsTransport.gtag(measurementId: $measurementId, region: ${region.name})';
}

/// The form of a Measurement ID of a GA4 web data stream.
@internal
final RegExp measurementIdPattern = RegExp(r'^G-[A-Z0-9]{4,20}$');
