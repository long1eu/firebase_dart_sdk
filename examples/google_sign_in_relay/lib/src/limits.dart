import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Which entry of `X-Forwarded-For` is the caller, counted from the right. 1 is the one the front end
/// adds, if nothing stands between it and the function. An assumption: the deploy scripts test it from
/// two networks before the relay is opened.
const int callerFromTheRight = 1;

/// The entries of a whole `X-Forwarded-For`, and the one the limits go by ('' if there is none).
({int entries, String used}) callerEntry(String? forwardedFor) {
  final List<String> all = forwardedFor?.split(',') ?? const <String>[];
  return (
    entries: forwardedFor == '' ? 0 : all.length,
    used: all.length < callerFromTheRight
        ? ''
        : all[all.length - callerFromTheRight].trim(),
  );
}

/// Who calls, by [callerEntry].
final class Caller {
  /// Of a whole `X-Forwarded-For`, or null when there is none.
  factory Caller(String? forwardedFor) {
    final Uint8List? raw = InternetAddress.tryParse(
      callerEntry(forwardedFor).used,
    )?.rawAddress;
    if (raw == null) {
      return const Caller._('none', null, <int>[]);
    }
    String hex(int bytes) => raw
        .take(bytes)
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (raw.length == 4) {
      return Caller._('4:${hex(4)}', null, raw.sublist(0, 2));
    }
    if (hex(12) == '00000000000000000000ffff') {
      return Caller._('4:${hex(16).substring(24)}', null, raw.sublist(12, 14));
    }
    return Caller._('64:${hex(8)}', '48:${hex(6)}', raw.sublist(0, 4));
  }
  const Caller._(this.key, this._wide, this._coarse);

  /// The IPv4 address, or the /64 of an IPv6 one.
  final String key;
  final String? _wide;

  /// What the shared buckets go by: an IPv4 /16, an IPv6 /32.
  final List<int> _coarse;
}

/// The limits of this instance: fixed windows of a minute, and reads that are open. A speed bump,
/// not a guarantee: other instances and the next start count anew.
final class Limits {
  /// [_now] is in milliseconds and never goes back.
  Limits(this._now);

  final int Function() _now;

  static const int _perAddress = 60;
  static const int _perWide = 300;
  static const int _perShared = 300;
  static const int _calls = 600;
  static const int _maxKeys = 10000;
  static const int _readsPerAddress = 4;
  static const int _reads = 60;

  int _window = -1;
  final Map<String, int> _counts = <String, int>{};
  final List<int> _shared = List<int>.filled(256, 0);
  int _callCount = 0;
  final int _seed = Random.secure().nextInt(1 << 32);
  final Map<String, int> _open = <String, int>{};
  int _openAll = 0;

  /// How many keys the window has.
  int get keys => _counts.length;

  void _turn() {
    final int window = _now() ~/ 60000;
    if (window != _window) {
      _window = window;
      _counts.clear();
      _shared.fillRange(0, _shared.length, 0);
      _callCount = 0;
    }
  }

  /// Counts a request of [caller], or refuses it. Every check comes before any insert.
  bool admit(Caller caller) {
    _turn();
    final String? wide = caller._wide;
    final int? ofWide = wide == null ? null : _counts[wide];
    final int? ofKey = _counts[caller.key];
    if ((ofWide ?? 0) >= _perWide || (ofKey ?? 0) >= _perAddress) {
      return false;
    }
    final int missing =
        (ofKey == null ? 1 : 0) + (wide != null && ofWide == null ? 1 : 0);
    if (missing > 0 && _counts.length + missing > _maxKeys) {
      final int bucket = _bucket(caller);
      if (_shared[bucket] >= _perShared) {
        return false;
      }
      _shared[bucket]++;
      if (wide != null && ofWide != null) {
        _counts[wide] = ofWide + 1;
      }
      return true;
    }
    _counts[caller.key] = (ofKey ?? 0) + 1;
    if (wide != null) {
      _counts[wide] = (ofWide ?? 0) + 1;
    }
    return true;
  }

  int _bucket(Caller caller) {
    int hash = _seed;
    for (final int b in caller._coarse) {
      hash = ((hash ^ b) * 0x01000193) & 0xffffffff;
    }
    return (hash ^ (hash >> 16)) & 0xff;
  }

  /// Counts a call to Google, or refuses it.
  bool admitCall() {
    _turn();
    if (_callCount >= _calls) {
      return false;
    }
    _callCount++;
    return true;
  }

  /// Takes one of the reads of a body that may be open at a time; [endRead] gives it back.
  bool startRead(String key) {
    final int open = _open[key] ?? 0;
    if (_openAll >= _reads || open >= _readsPerAddress) {
      return false;
    }
    _open[key] = open + 1;
    _openAll++;
    return true;
  }

  /// Gives back what [startRead] took.
  void endRead(String key) {
    final int open = _open[key]! - 1;
    if (open == 0) {
      _open.remove(key);
    } else {
      _open[key] = open;
    }
    _openAll--;
  }
}
