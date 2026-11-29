import 'dart:convert';

import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/secrets.dart';

/// The style of every page: system font, light and dark from the system setting.
const String pageStyle =
    ':root{color-scheme:light dark}'
    'body{font:16px/1.5 system-ui,sans-serif;max-width:32em;margin:15vh auto;padding:0 16px}';

/// What a message page runs when its address carried a query: the entry of the browser's history
/// is replaced by the same address without it, so an answer in the query (`code`, `state`) does
/// not stay in the history or in the address bar.
const String dropQueryScript =
    'history.replaceState(null,"",location.pathname)';

/// The content security policy of a message page whose style carries [nonce]: that style only,
/// and with [dropQuery] the script with the same nonce ([dropQueryScript]).
String messageContentSecurityPolicy(String nonce, {bool dropQuery = false}) =>
    "default-src 'none'; style-src 'nonce-$nonce'; "
    "${dropQuery ? "script-src 'nonce-$nonce'; " : ''}base-uri 'none'; "
    "form-action 'none'; frame-ancestors 'none'";

/// The document and the content security policy of [page]. A message page gets a new nonce for
/// its style on every call (every response), and with [dropQuery] the [dropQueryScript]. A page
/// with its own HTML is sent as it is.
({String html, String contentSecurityPolicy}) renderPage(
  SecurePage page, {
  bool dropQuery = false,
}) {
  final String? html = page.html;
  if (html != null) {
    return (html: html, contentSecurityPolicy: page.contentSecurityPolicy!);
  }
  const HtmlEscape escape = HtmlEscape();
  final String nonce = randomNonce();
  final String title = escape.convert(page.title ?? '');
  return (
    html:
        '<!doctype html><html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width, initial-scale=1">'
        '<meta name="color-scheme" content="light dark">'
        '<title>$title</title><style nonce="$nonce">$pageStyle</style>'
        '</head><body><h1>$title</h1><p>${escape.convert(page.text ?? '')}</p>'
        '${dropQuery ? '<script nonce="$nonce">$dropQueryScript</script>' : ''}</body></html>',
    contentSecurityPolicy: messageContentSecurityPolicy(
      nonce,
      dropQuery: dropQuery,
    ),
  );
}
