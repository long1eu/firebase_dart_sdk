// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// JWTs (ID tokens, App Check tokens): three base64url parts, the first one a JSON object (`eyJ`).
final RegExp _jwt = RegExp(
  r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*',
);

/// The value of an authorization header or a `token=` style field.
final RegExp _labelled = RegExp(
  r'((?:bearer|token|access_token|id_token|refresh_token)\s*[:=]?\s+|'
  r'(?:token|access_token|id_token|refresh_token)\s*[:=]\s*)'
  r'''["']?[A-Za-z0-9._~+/=-]{16,}''',
  caseSensitive: false,
);

/// Long runs of token characters (opaque OAuth tokens such as `ya29.`..., API keys): no word of a message is that
/// long.
final RegExp _opaque = RegExp(r'[A-Za-z0-9._~+/=-]{40,}');

/// A UUID standing by itself, in either case: an App Check debug token is one, and with 36 characters and no label
/// neither rule above sees it.
///
/// Not one that is a segment of a path (`/` before it), which is how a document id that happens to be a UUID shows
/// up in the text of a transport error: a debug token is never part of a path. Group 1 is the character before it,
/// which is kept (no lookbehind: older Safari has none).
final RegExp _uuid = RegExp(
  r'(^|[^A-Za-z0-9/_-])'
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
  r'(?![A-Za-z0-9-])',
  caseSensitive: false,
);

/// Returns [text] with everything that looks like a credential replaced by `<redacted>`.
///
/// For the text of errors that come from auth and App Check providers and from the HTTP layer of the web transport
/// (whose requests carry the tokens), which the SDK logs and passes on: a provider may put the token it failed to
/// use into its exception message. The rest of the message stays readable.
///
/// Only for those texts. It is not applied to the messages of the backend or to anything that holds user data: a
/// document id may look like a token.
String redactTokens(String text) {
  return text
      .replaceAll(_jwt, '<redacted>')
      .replaceAllMapped(_labelled, (Match m) => '${m[1]}<redacted>')
      .replaceAllMapped(_uuid, (Match m) => '${m[1]}<redacted>')
      .replaceAll(_opaque, '<redacted>');
}
