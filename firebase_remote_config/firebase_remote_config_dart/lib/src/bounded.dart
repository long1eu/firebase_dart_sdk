/// The largest millisecond count, either side of the epoch, that [DateTime] accepts: 8.64e15.
///
/// Every stored time is read with this bound, so building its [DateTime] cannot throw.
const int maxDateMillis = 8640000000000000;
