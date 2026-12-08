// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'dart:async';

import 'user.dart';

/// A CredentialsProvider has a method to fetch an authorization token.
abstract class CredentialsProvider {
  /// Requests token for the current user. Use [invalidateToken] to
  /// force-refresh the token. Returns future that will be completed with the
  /// current token.
  Future<String?> get token;

  /// Marks the last retrieved token as invalid, making the next [token] request
  /// force refresh the token.
  void invalidateToken();

  /// Stream that will receive credential changes (sign-in / sign-out, token
  /// changes). It is immediately called once with the initial user.
  Stream<User> get onChange;
}

/// Thrown by [CredentialsProvider.token] when the signed-in user is no longer the one the request was made for: the
/// user last published on [CredentialsProvider.onChange] when the request asked for its token. No token is given, so a
/// token of the new user never goes out with a request (and the writes) of the earlier one. The request fails and is
/// tried again after the client switched to the new user.
class CredentialsUserChangedException implements Exception {
  /// Creates the exception.
  const CredentialsUserChangedException();

  @override
  String toString() =>
      'CredentialsUserChangedException: the signed-in user changed while the request was being authorized';
}
