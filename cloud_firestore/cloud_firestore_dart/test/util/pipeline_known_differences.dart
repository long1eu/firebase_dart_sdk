// The differences between local pipeline evaluation and the Enterprise
// edition emulator that are known and explained, shared by the property
// tests of expressions and of whole pipelines.

import 'property_pipeline_stages.dart';

/// A difference between the local evaluator and the emulator that is
/// understood: the reason, or null for a difference that fails the test.
///
/// Keep this list short and every entry explained: it is the list of what
/// local evaluation does differently on purpose or can not do.
String? knownDifference(
  String expression,
  String document,
  String local,
  String remote,
) {
  if (_mapParts.hasMatch(expression)) {
    return 'the order of the keys of a map that an expression built '
        '(map_set, map_merge, map_remove, map) is not specified: the '
        'emulator returns them as its hash map has them, the evaluator '
        'sorted';
  }
  if (local == 'error' && _decidedOverDivisionByZero(expression, remote)) {
    return 'emulator v1.23.0: in and/or/nor a deciding constant (false for '
        'and, true for or and nor) wins over a division by zero in another '
        'argument, but not over a type error; the evaluator has one kind of '
        'error and returns it';
  }
  return null;
}

/// Why the emulator fails with an error that is not INVALID_ARGUMENT (the
/// whole pipeline fails, also inside `if_error`) for [expression], or null
/// when that is not a known defect.
String? knownEmulatorFailure(String expression) {
  if (_splitOfConcat.hasMatch(expression)) {
    return 'emulator: split() with string_concat(), concat() or join() '
        'somewhere in its value or delimiter fails the pipeline with '
        'INTERNAL, whatever the documents are';
  }
  if (expression.contains('mod(') &&
      (expression.contains('Decimal128') ||
          expression.contains('Field(dec)'))) {
    return 'emulator: mod() of decimal128 numbers whose integer quotient has '
        'more than 34 digits fails the pipeline with INTERNAL; the evaluator '
        'returns the exact remainder';
  }
  if (expression.contains('round(') &&
      (expression.contains('Decimal128') ||
          expression.contains('Field(dec)'))) {
    return 'emulator: round(decimal128, places) of a value between -1 and 1 '
        'fails the pipeline with INTERNAL; the evaluator rounds it';
  }
  return null;
}

final RegExp _splitOfConcat = RegExp(
  r'split\(.*\b(string_concat|concat|join)\(',
);

/// Whether [expression] is `and`, `or` or `nor` (at the top) with a direct
/// argument that divides by the constant zero and a direct argument that is
/// the constant deciding it, and [remote] is the decided result.
bool _decidedOverDivisionByZero(String expression, String remote) {
  final Match? call = _logicalCall.matchAsPrefix(expression);
  if (call == null) {
    return false;
  }
  final String name = call[1]!;
  final List<String>? args = _topLevelArguments(
    expression.substring(call.end, expression.length - 1),
  );
  if (args == null) {
    return false;
  }
  final bool deciding = name != 'and';
  final bool result = name == 'or';
  return remote == 'Bool($result)' &&
      args.contains('Constant($deciding)') &&
      args.any(_divisionByZero.hasMatch);
}

/// The arguments of a call, split at the commas outside parentheses and
/// brackets; null if they do not balance or the call does not end there.
List<String>? _topLevelArguments(String text) {
  final List<String> args = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (--depth < 0) {
        return null;
      }
    } else if (c == ',' && depth == 0) {
      args.add(text.substring(start, i).trim());
      start = i + 1;
    }
  }
  if (depth != 0) {
    return null;
  }
  return args..add(text.substring(start).trim());
}

final RegExp _logicalCall = RegExp(r'(and|or|nor)\((?=.*\)$)');
final RegExp _divisionByZero = RegExp(
  r'^divide\((Constant\(-?\d+(\.\d+)?\)), Constant\(0(\.0)?\)\)$',
);
final RegExp _mapParts = RegExp(r'map_(keys|values|entries)\(');

/// A difference between the local pipeline executor and the emulator for a
/// whole pipeline ([description] lists its stages) that is understood: the
/// reason, or null. [local] or [remote] is null for a pipeline that failed
/// there.
String? knownPipelineDifference(
  String description,
  List<PipelineRow>? local,
  List<PipelineRow>? remote, {
  required bool ordered,
}) {
  final String? expression = knownDifference(description, '', '', '');
  if (expression != null) {
    return expression;
  }
  if (remote == null && local != null) {
    final String? failure = knownEmulatorFailure(description);
    if (failure != null) {
      return failure;
    }
  }
  if (local != null &&
      remote != null &&
      (description.contains('distinct(') ||
          description.contains('groups: [') &&
              !description.contains('groups: []')) &&
      sameRows(local, remote, ordered: ordered, loose: true)) {
    return 'which of equal values (1 and 1.0, 0 and -0.0, null and a missing '
        'value) a group of distinct() or aggregate() shows is not specified';
  }
  return null;
}
