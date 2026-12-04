import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart' as fd;
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';

import 'errors.dart';
import 'firebase_functions.dart';

/// The implementation of [HttpsCallablePlatform] on top of
/// `cloud_functions_dart`.
///
/// It reads [options] at each call, as the native plugins do: the timeout,
/// the limited-use App Check token and, for [stream], `webAbortSignal`.
class DartHttpsCallable extends HttpsCallablePlatform {
  /// The callable [name], or the one at [uri], of [functions].
  DartHttpsCallable(
    DartFirebaseFunctions super.functions,
    super.origin,
    super.name,
    super.options,
    super.uri,
  );

  DartFirebaseFunctions get _functions => functions as DartFirebaseFunctions;

  /// The `cloud_functions_dart` callable with the current [options]. Throws
  /// what the client throws for an invalid name, URL, region or timeout.
  fd.HttpsCallable _callable() {
    final fd.FirebaseFunctions client = _functions.clientFor(origin);
    final fd.HttpsCallableOptions callableOptions = fd.HttpsCallableOptions(
      timeout: options.timeout,
      limitedUseAppCheckTokens: options.limitedUseAppCheckToken,
    );
    final String? name = this.name;
    if (name != null) {
      return client.httpsCallable(name, options: callableOptions);
    }
    return client.httpsCallableFromUrl(uri!, options: callableOptions);
  }

  /// Calls the function with [parameters] and returns what it returned.
  ///
  /// The call is limited by `options.timeout` (FlutterFire's 60 seconds by
  /// default), which covers the token fetch. `webAbortSignal` is not read,
  /// as on the web.
  @override
  Future<dynamic> call([dynamic parameters]) => guard(() async {
    final fd.HttpsCallableResult<Object?> result = await _callable()
        .call<Object?>(parameters);
    return result.data;
  });

  /// Calls a streaming function with [parameters]: each chunk as
  /// `{'message': chunk}`, then the result as `{'result': result}`, the
  /// events `cloud_functions` turns into `Chunk` and `Result`.
  ///
  /// The request goes when the stream is listened to. A cancel of the
  /// returned stream's subscription aborts the request, but
  /// `HttpsCallable.stream` of `cloud_functions` (7.1.0) listens through
  /// `asBroadcastStream()` without `onCancel`, so a cancel of the app's
  /// subscription never reaches this stream: the request goes on until the
  /// function ends it. What ends it early is `webAbortSignal`, honoured on
  /// every platform (an `Abort` ends the stream with `cancelled` before
  /// anything is sent, a `TimeLimit` with `cancelled` when the time is up,
  /// also while chunks arrive; `Any` combines them), the delete of the app,
  /// or `options.timeout`, which limits the wait for the answer and each
  /// silence of the stream after it.
  @override
  Stream<dynamic> stream(Object? parameters) {
    StreamSubscription<fd.CallableStreamEvent>? inner;
    Timer? limit;
    late final StreamController<Object?> controller;

    void fail(Object error, StackTrace stackTrace) {
      controller.addError(convertError(error, stackTrace), stackTrace);
    }

    void end() {
      limit?.cancel();
      if (!controller.isClosed) {
        unawaited(controller.close());
      }
    }

    void cancelled() {
      final StackTrace stackTrace = StackTrace.current;
      controller.addError(
        FirebaseFunctionsException(
          code: 'cancelled',
          message: 'The call was cancelled.',
          stackTrace: stackTrace,
        ),
        stackTrace,
      );
      end();
    }

    controller = StreamController<Object?>(
      onListen: () {
        final _Signal signal = _Signal.of(options.webAbortSignal);
        if (signal.aborted) {
          cancelled();
          return;
        }
        final Stream<fd.CallableStreamEvent> events;
        try {
          events = _callable().stream(parameters);
        } catch (error, stackTrace) {
          fail(error, stackTrace);
          end();
          return;
        }
        inner = events.listen(
          (fd.CallableStreamEvent event) => controller.add(switch (event) {
            fd.CallableMessage() => <String, Object?>{'message': event.data},
            fd.CallableResult() => <String, Object?>{'result': event.data},
          }),
          onError: fail,
          onDone: end,
        );
        final Duration? time = signal.limit;
        if (time != null) {
          limit = Timer(time, () {
            final Future<void>? cancelling = inner?.cancel();
            inner = null;
            if (cancelling != null) {
              unawaited(cancelling);
            }
            if (!controller.isClosed) {
              cancelled();
            }
          });
        }
      },
      onPause: () => inner?.pause(),
      onResume: () => inner?.resume(),
      onCancel: () {
        limit?.cancel();
        final Future<void>? cancelling = inner?.cancel();
        inner = null;
        return cancelling;
      },
    );
    return controller.stream;
  }
}

/// What a `webAbortSignal` asks for: a cancel before the call, or a limit
/// on the whole call.
final class _Signal {
  const _Signal({this.aborted = false, this.limit});

  /// [signal] folded: `Any` is aborted when one of its signals is, and its
  /// limit is the shortest of theirs.
  factory _Signal.of(AbortSignal? signal) {
    switch (signal) {
      case null:
        return const _Signal();
      case Abort():
        return const _Signal(aborted: true);
      case TimeLimit(:final Duration time):
        return _Signal(limit: time);
      case Any(:final List<AbortSignal> signals):
        bool aborted = false;
        Duration? limit;
        for (final AbortSignal each in signals) {
          final _Signal folded = _Signal.of(each);
          aborted = aborted || folded.aborted;
          final Duration? time = folded.limit;
          if (time != null && (limit == null || time < limit)) {
            limit = time;
          }
        }
        return _Signal(aborted: aborted, limit: limit);
    }
  }

  final bool aborted;
  final Duration? limit;
}
