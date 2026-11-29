import 'dart:async';

/// Intercepts error events and switches to a recovery stream created by the
/// provided recoveryFn function.
///
/// The OnErrorResumeStreamTransformer intercepts an onError notification from
/// the source Stream. Instead of passing the error through to any
/// listeners, it replaces it with another Stream of items created by the
/// recoveryFn.
///
/// The recoveryFn receives the emitted error and returns a Stream. You can
/// perform logic in the recoveryFn to return different Streams based on the
/// type of error that was emitted.
///
/// ### Example
///
///     new Observable<int>.error(new Exception())
///       .onErrorResume((dynamic e) =>
///           new Observable.just(e is StateError ? 1 : 0)
///       .listen(print); // prints 0
class OnErrorResumeStreamTransformer<T> extends StreamTransformerBase<T, T> {
  /// Creates a transformer that, when the source stream emits an error, continues with the stream that [recoveryFn]
  /// returns for that error.
  OnErrorResumeStreamTransformer(Stream<T> Function(dynamic error) recoveryFn)
    : transformer = _buildTransformer<T>(
        (dynamic error, [StackTrace? stackTrace]) => recoveryFn(error),
      );

  /// The underlying transformer that implements the behaviour.
  final StreamTransformer<T, T> transformer;

  @override
  Stream<T> bind(Stream<T> stream) => transformer.bind(stream);

  static StreamTransformer<T, T> _buildTransformer<T>(
    Stream<T> Function(dynamic error, [StackTrace? stackTrace]) recoveryFn,
  ) {
    return StreamTransformer<T, T>((Stream<T> input, bool cancelOnError) {
      StreamSubscription<T>? inputSubscription;
      StreamSubscription<T>? recoverySubscription;
      late StreamController<T> controller;
      bool shouldCloseController = true;

      void safeClose() {
        if (shouldCloseController) {
          controller.close();
        }
      }

      controller = StreamController<T>(
        sync: true,
        onListen: () {
          inputSubscription = input.listen(
            controller.add,
            onError: (dynamic e, StackTrace s) {
              shouldCloseController = false;

              recoverySubscription = recoveryFn(e, s).listen(
                controller.add,
                onError: controller.addError,
                onDone: controller.close,
                cancelOnError: cancelOnError,
              );

              inputSubscription?.cancel();
            },
            onDone: safeClose,
            cancelOnError: cancelOnError,
          );
        },
        onPause: () {
          inputSubscription?.pause();
          recoverySubscription?.pause();
        },
        onResume: () {
          inputSubscription?.resume();
          recoverySubscription?.resume();
        },
        // The returned future is awaited by `cancel()`.
        // ignore: void_checks
        onCancel: () {
          return Future.wait<void>(<Future<void>>[
            if (inputSubscription != null) inputSubscription!.cancel(),
            if (recoverySubscription != null) recoverySubscription!.cancel(),
          ]);
        },
      );

      return controller.stream.listen(null);
    });
  }
}
