import 'package:release_plan/semver.dart';
import 'package:test/test.dart';

void main() {
  bool allows(String constraint, String version) =>
      VersionConstraint.parse(constraint).allows(Version.parse(version));

  test('versions order as in semver', () {
    final List<String> sorted = <String>[
      '0.1.0-dev.1',
      '0.1.0-dev.2',
      '0.1.0-dev.10',
      '0.1.0',
      '0.1.1',
      '0.2.0',
      '1.0.0',
    ];
    final List<Version> parsed = sorted.reversed.map(Version.parse).toList()
      ..sort();
    expect(parsed.map((Version v) => '$v'), sorted);
    expect(Version.tryParse('1.0'), isNull);
  });

  test('caret', () {
    expect(allows('^0.2.4', '0.2.4'), isTrue);
    expect(allows('^0.2.4', '0.2.9'), isTrue);
    expect(allows('^0.2.4', '0.2.3'), isFalse);
    expect(allows('^0.2.4', '0.3.0'), isFalse);
    expect(allows('^0.2.4', '0.3.0-dev.1'), isFalse);
    expect(allows('^0.0.3', '0.0.4'), isFalse);
    expect(allows('^1.2.0', '1.9.0'), isTrue);
    expect(allows('^1.2.0', '2.0.0'), isFalse);
    expect(allows('^0.1.0-dev.1', '0.1.0-dev.2'), isTrue);
    expect(allows('^0.1.0-dev.1', '0.1.0'), isTrue);
  });

  test('ranges, exact versions and any, with or without quotes', () {
    expect(allows("'>=0.2.0 <0.4.0'", '0.3.9'), isTrue);
    expect(allows("'>=0.2.0 <0.4.0'", '0.4.0'), isFalse);
    expect(allows('">=0.2.0 <0.4.0"', '0.1.9'), isFalse);
    expect(allows('>0.2.0 <=0.4.0', '0.4.0'), isTrue);
    expect(allows('>0.2.0', '0.2.0'), isFalse);
    expect(allows('<0.4.0', '0.4.0-dev.1'), isFalse);
    expect(allows('<0.4.0-dev.2', '0.4.0-dev.1'), isTrue);
    // pub_semver keeps the pre-releases of the bound when it has build metadata, or when the
    // lower bound is a pre-release of that same version.
    expect(allows('<2.0.0+1', '2.0.0-dev.1'), isTrue);
    expect(allows("'>=2.0.0-dev.1 <2.0.0'", '2.0.0-dev.2'), isTrue);
    expect(allows("'>=1.9.0-dev.1 <2.0.0'", '2.0.0-dev.2'), isFalse);
    expect(allows('0.2.0', '0.2.0'), isTrue);
    expect(allows('0.2.0', '0.2.1'), isFalse);
    expect(allows('any', '9.9.9'), isTrue);
    expect(VersionConstraint.tryParse('~>1.0.0'), isNull);
    expect(VersionConstraint.tryParse(''), isNull);
  });

  test('allowsAny ignores what is not a version', () {
    final VersionConstraint c = VersionConstraint.parse('^0.1.3');
    expect(c.allowsAny(<String>['0.1.2', 'x', '0.1.5']), isTrue);
    expect(c.allowsAny(<String>['0.1.2', '0.2.0']), isFalse);
    expect(c.allowsAny(<String>[]), isFalse);
  });

  test('raisedTo keeps the form', () {
    String raised(String c, String v) =>
        VersionConstraint.parse(c).raisedTo(Version.parse(v));
    expect(raised('^0.2.4', '0.3.0'), '^0.3.0');
    expect(raised('0.2.4', '0.3.0'), '0.3.0');
    expect(raised("'>=0.2.0 <0.4.0'", '0.4.0'), "'>=0.4.0 <0.5.0'");
    expect(raised("'>=0.2.0 <0.9.0'", '0.4.0'), "'>=0.4.0 <0.9.0'");
    expect(raised('any', '0.4.0'), 'any');
  });
}
