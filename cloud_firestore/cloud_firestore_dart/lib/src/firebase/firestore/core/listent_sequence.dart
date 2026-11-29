// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

/// Implements a monotonic sequence starting after an initial value.
class ListenSequence {
  /// Creates a sequence that continues after [_previousSequenceNumber]; the first [next] is that number plus one.
  ListenSequence(this._previousSequenceNumber);

  /// The value for a sequence number that is not set.
  static const int invalid = -1;

  int _previousSequenceNumber;

  /// => Returns the next number of the sequence; each read advances it by one, so the numbers are unique and
  /// increasing.
  int get next => ++_previousSequenceNumber;

  /// Makes the sequence continue after [sequenceNumber] if it is not past it already.
  void advanceTo(int sequenceNumber) {
    if (sequenceNumber > _previousSequenceNumber) {
      _previousSequenceNumber = sequenceNumber;
    }
  }
}
