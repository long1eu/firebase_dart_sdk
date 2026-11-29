// File created by
// Lung Razvan <long1eu>
// on 19/09/2018

import 'dart:async';

/// A callback with no arguments and no result.
typedef Runnable = void Function();

/// A function that produces a value asynchronously.
typedef Supplier<T> = Future<T> Function();

/// A callback that takes a [value] and returns nothing.
typedef Consumer<T> = void Function(T value);

/// An operation that runs inside a transaction and produces a value asynchronously.
typedef Transaction<T> = Future<T> Function();
