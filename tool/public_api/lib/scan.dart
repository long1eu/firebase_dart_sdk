/// Finds the parts of a package's exported API that expose internals.
///
/// A [Violation] is one of:
///  * `internal-type:<Name>`: a public signature (a parameter, a return or field type, a supertype, a
///    type argument, a type parameter bound) names a type whose name contains `Internal`, or the
///    exported type itself is so named;
///  * `internal-ctor`: a public constructor named `internal`;
///  * `internal-annotation`: an exported declaration, member or parameter annotated `@internal`;
///  * `visible-for-testing`: the same with `@visibleForTesting`, except the sanctioned test seam: a
///    constructor named `test` or `forTesting` (see [isTestSeam]).
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:path/path.dart' as p;

/// One finding. [key] is the stable identity recorded in the allow-list.
final class Violation implements Comparable<Violation> {
  const Violation(this.package, this.path, this.rule);

  /// The pub package name.
  final String package;

  /// The declaration, as `Type`, `Type.member`, `Type.member(parameter)` or `function`.
  final String path;

  /// One of the rules in the library comment.
  final String rule;

  String get key => '$package|$path|$rule';

  @override
  int compareTo(Violation other) => key.compareTo(other.key);

  @override
  bool operator ==(Object other) => other is Violation && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => key;
}

/// Whether [name] is a constructor name that the test-seam convention allows to carry
/// `@visibleForTesting`.
bool isTestSeam(String? name) => name == 'test' || name == 'forTesting';

final RegExp _internalName = RegExp('Internal');

/// Thrown by [scanPackage] when the package cannot be scanned reliably: a library under `lib/` does not
/// resolve, or the analyzer reports an error in it. The scan fails closed, so a broken package is never
/// read as one without findings.
final class ScanException implements Exception {
  const ScanException(this.package, this.problems);

  /// The pub package name.
  final String package;

  /// One line per problem: the file (relative to the package) and what is wrong.
  final List<String> problems;

  @override
  String toString() =>
      '$package cannot be scanned:\n  ${problems.join('\n  ')}';
}

/// Scans the package at [packageDir]: every library directly under `lib/` (not `lib/src/`) that is
/// not a part. `dart pub get` must have run there. Returns the sorted, de-duplicated findings.
///
/// Throws a [ScanException] when an entry library does not resolve or the analyzer reports an error in
/// any Dart file under `lib/` that the package's analysis options do not exclude: an unresolved type
/// would otherwise hide what it names.
Future<List<Violation>> scanPackage(
  String packageDir,
  String packageName,
) async {
  final String root = p.normalize(p.absolute(packageDir));
  final Directory lib = Directory(p.join(root, 'lib'));
  final List<File> entries =
      lib
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  final AnalysisContextCollection collection = AnalysisContextCollection(
    includedPaths: <String>[root],
  );
  final Set<Violation> found = <Violation>{};
  final Set<Element> seen = <Element>{};
  final List<String> problems = <String>[];
  for (final File file
      in lib
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path))) {
    // A file the package's analysis_options excludes (generated code) has no context; the entry
    // libraries below still fail on what of it they cannot resolve.
    final AnalysisContext? context = collection.contexts
        .where((AnalysisContext c) => c.contextRoot.isAnalyzed(file.path))
        .firstOrNull;
    if (context == null) {
      continue;
    }
    final SomeErrorsResult errors = await context.currentSession.getErrors(
      file.path,
    );
    final String rel = p.relative(file.path, from: root);
    if (errors is! ErrorsResult) {
      problems.add('$rel: not analyzed (${errors.runtimeType})');
      continue;
    }
    for (final Diagnostic d in errors.diagnostics) {
      if (d.severity == Severity.error) {
        final int line = errors.lineInfo.getLocation(d.offset).lineNumber;
        problems.add('$rel:$line: ${d.message}');
      }
    }
  }
  for (final File entry in entries) {
    final context = collection.contextFor(entry.path);
    final result = await context.currentSession.getLibraryByUri(
      Uri.file(entry.path).toString(),
    );
    if (result is NotLibraryButPartResult) {
      continue;
    }
    if (result is! LibraryElementResult) {
      problems.add(
        '${p.relative(entry.path, from: root)}: does not resolve (${result.runtimeType})',
      );
      continue;
    }
    for (final Element element
        in result.element.exportNamespace.definedNames2.values) {
      if (!seen.add(element)) {
        continue;
      }
      _scanElement(packageName, element, found);
    }
  }
  if (problems.isNotEmpty) {
    throw ScanException(packageName, problems);
  }
  return found.toList()..sort();
}

void _scanElement(String pkg, Element element, Set<Violation> out) {
  final String? name = element.name;
  if (name == null || name.startsWith('_')) {
    return;
  }
  void add(String path, String rule) => out.add(Violation(pkg, path, rule));

  _annotations(element, name, add);
  if (_internalName.hasMatch(name)) {
    add(name, 'internal-type:$name');
  }

  switch (element) {
    case InterfaceElement():
      _types(
        <DartType?>[
          element.supertype,
          ...element.interfaces,
          ...element.mixins,
        ],
        name,
        add,
      );
      _typeParameters(element.typeParameters, name, add);
      for (final ConstructorElement c in element.constructors) {
        final String? cn = c.name;
        if (cn != null && cn.startsWith('_')) {
          continue;
        }
        final String path = cn == null || cn == 'new' ? name : '$name.$cn';
        if (cn == 'internal') {
          add(path, 'internal-ctor');
        }
        _annotations(c, path, add, seam: isTestSeam(cn));
        _executable(c, path, add);
      }
      for (final ExecutableElement m in <ExecutableElement>[
        ...element.methods,
        ...element.getters,
        ...element.setters,
      ]) {
        _member(m, name, add);
      }
      for (final FieldElement f in element.fields) {
        final String? fn = f.name;
        if (fn == null || fn.startsWith('_')) {
          continue;
        }
        _annotations(f, '$name.$fn', add);
        _types(<DartType?>[f.type], '$name.$fn', add);
      }
    case ExtensionElement():
      _types(<DartType?>[element.extendedType], name, add);
      _typeParameters(element.typeParameters, name, add);
      for (final ExecutableElement m in <ExecutableElement>[
        ...element.methods,
        ...element.getters,
        ...element.setters,
      ]) {
        _member(m, name, add);
      }
    case TypeAliasElement():
      _types(<DartType?>[element.aliasedType], name, add);
      _typeParameters(element.typeParameters, name, add);
    case ExecutableElement():
      _executable(element, name, add);
    case TopLevelVariableElement():
      _types(<DartType?>[element.type], name, add);
    default:
      break;
  }
}

void _member(
  ExecutableElement m,
  String owner,
  void Function(String, String) add,
) {
  final String? mn = m.name;
  if (mn == null || mn.startsWith('_')) {
    return;
  }
  final String path = '$owner.$mn';
  _annotations(m, path, add);
  _executable(m, path, add);
}

void _executable(
  ExecutableElement e,
  String path,
  void Function(String, String) add,
) {
  _types(<DartType?>[e.returnType], path, add);
  _typeParameters(e.typeParameters, path, add);
  // A setter's value has the type of its getter, which is reported already.
  for (final FormalParameterElement param
      in e is SetterElement
          ? const <FormalParameterElement>[]
          : e.formalParameters) {
    final String? pn = param.name;
    if (pn == null || pn.startsWith('_')) {
      continue; // not nameable by a caller
    }
    _annotations(param, '$path($pn)', add);
    _types(<DartType?>[param.type], '$path($pn)', add);
  }
}

void _typeParameters(
  List<TypeParameterElement> params,
  String path,
  void Function(String, String) add,
) => _types(params.map((TypeParameterElement t) => t.bound), path, add);

void _annotations(
  Element e,
  String path,
  void Function(String, String) add, {
  bool seam = false,
}) {
  final Metadata m = e.metadata;
  if (m.hasInternal) {
    add(path, 'internal-annotation');
  }
  if (m.hasVisibleForTesting && !seam) {
    add(path, 'visible-for-testing');
  }
}

void _types(
  Iterable<DartType?> types,
  String path,
  void Function(String, String) add,
) {
  final Set<String> names = <String>{};
  for (final DartType? t in types) {
    _collect(t, names, <DartType>{});
  }
  for (final String n in names) {
    add(path, 'internal-type:$n');
  }
}

void _collect(DartType? t, Set<String> names, Set<DartType> visiting) {
  if (t == null || !visiting.add(t)) {
    return;
  }
  final String? alias = t.alias?.element.name;
  if (alias != null && _internalName.hasMatch(alias)) {
    names.add(alias);
  }
  switch (t) {
    case InterfaceType():
      final String? n = t.element.name;
      if (n != null && _internalName.hasMatch(n)) {
        names.add(n);
      }
      for (final DartType a in t.typeArguments) {
        _collect(a, names, visiting);
      }
    case FunctionType():
      _collect(t.returnType, names, visiting);
      for (final FormalParameterElement param in t.formalParameters) {
        _collect(param.type, names, visiting);
      }
      for (final TypeParameterElement tp in t.typeParameters) {
        _collect(tp.bound, names, visiting);
      }
    case RecordType():
      for (final RecordTypeField f in <RecordTypeField>[
        ...t.positionalFields,
        ...t.namedFields,
      ]) {
        _collect(f.type, names, visiting);
      }
    default:
      break;
  }
}
