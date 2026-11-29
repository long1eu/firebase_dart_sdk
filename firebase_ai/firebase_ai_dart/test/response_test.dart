// The lenient decoding rules of §5.4: a field of the wrong type is absent, an unknown enum string is
// `unknown`, a part that is not understood is kept as an UnknownPart, an empty part object is dropped, and
// numbers are bounded. Below the top level nothing throws; at the top level a body that is not an object is
// `parse-failed`.
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Map<String, Object?> _json(String text) =>
    jsonDecode(text) as Map<String, Object?>;

GenerateContentResponse _response(Map<String, Object?> json) =>
    GenerateContentResponse.fromJson(json);

Candidate _candidate(Map<String, Object?> fields) =>
    _response(<String, Object?>{
      'candidates': <Object?>[fields],
    }).candidates.single;

Part _part(Map<String, Object?> json) => Content.fromJson(<String, Object?>{
  'role': 'model',
  'parts': <Object?>[json],
}).parts.single;

SafetyRating _rating(Map<String, Object?> json) => _response(<String, Object?>{
  'promptFeedback': <String, Object?>{
    'safetyRatings': <Object?>[json],
  },
}).promptFeedback!.safetyRatings.single;

UsageMetadata _usage(Map<String, Object?> json) =>
    _response(<String, Object?>{'usageMetadata': json}).usageMetadata!;

Matcher _code(String code) => isA<FirebaseAIException>().having(
  (FirebaseAIException e) => e.code,
  'code',
  code,
);

int _appCounter = 0;

/// A client over one fixed answer, for the two rules that need the whole call.
final class _Rig {
  _Rig(String body, {String contentType = 'application/json'}) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-api-key-marker',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'ai-response-${_appCounter++}',
    );
    ai = FirebaseAI.test(
      app: app,
      httpClient: MockClient(
        (http.Request request) async => http.Response(
          body,
          200,
          headers: <String, String>{'content-type': contentType},
        ),
      ),
      serverOrigin: Uri.parse('http://127.0.0.1:1'),
    );
    model = ai.generativeModel(model: 'gemini-test');
  }

  late final FirebaseApp app;
  late final FirebaseAI ai;
  late final GenerativeModel model;

  Future<void> close() async {
    await ai.close();
    await app.delete();
  }
}

final List<Content> _prompt = <Content>[Content.text('hi')];

const Map<String, Map<String, Object?>> _partsByKind =
    <String, Map<String, Object?>>{
      'text': <String, Object?>{'text': 'hi'},
      'inlineData': <String, Object?>{
        'inlineData': <String, Object?>{
          'mimeType': 'image/png',
          'data': 'AQID',
        },
      },
      'fileData': <String, Object?>{
        'fileData': <String, Object?>{
          'mimeType': 'image/png',
          'fileUri': 'gs://bucket/a.png',
        },
      },
      'functionCall': <String, Object?>{
        'functionCall': <String, Object?>{
          'name': 'f',
          'args': <String, Object?>{'a': 1},
        },
      },
      'functionResponse': <String, Object?>{
        'functionResponse': <String, Object?>{
          'name': 'f',
          'response': <String, Object?>{'a': 1},
        },
      },
      'executableCode': <String, Object?>{
        'executableCode': <String, Object?>{
          'language': 'PYTHON',
          'code': 'print(1)',
        },
      },
      'codeExecutionResult': <String, Object?>{
        'codeExecutionResult': <String, Object?>{
          'outcome': 'OUTCOME_OK',
          'output': '1',
        },
      },
      'an unknown part': <String, Object?>{
        'somethingNew': <String, Object?>{'x': 1},
      },
    };

void main() {
  group('wrong types are absent, and stay in raw', () {
    test('candidates that are not a list of objects', () {
      expect(
        _response(<String, Object?>{'candidates': 'x'}).candidates,
        isEmpty,
      );
      final GenerateContentResponse response = _response(<String, Object?>{
        'candidates': <Object?>[
          1,
          null,
          'a',
          <Object?>[],
          <String, Object?>{'finishReason': 'STOP'},
        ],
      });
      expect(response.candidates, hasLength(1));
      expect(
        response.candidates.single.index,
        4,
        reason: 'a missing index is the position in the list on the wire',
      );
    });

    test('promptFeedback and usageMetadata that are not objects', () {
      final GenerateContentResponse response = _response(<String, Object?>{
        'promptFeedback': 'x',
        'usageMetadata': <Object?>[],
      });
      expect(response.promptFeedback, isNull);
      expect(response.usageMetadata, isNull);
      expect(response.raw['promptFeedback'], 'x');
    });

    test('a finish reason and a finish message that are not strings', () {
      final Candidate candidate = _candidate(<String, Object?>{
        'finishReason': 5,
        'finishMessage': 5,
        'safetyRatings': 'x',
        'citationMetadata': 'x',
        'groundingMetadata': <Object?>[],
        'urlContextMetadata': 3,
      });
      expect(candidate.finishReason, isNull);
      expect(candidate.finishMessage, isNull);
      expect(candidate.safetyRatings, isEmpty);
      expect(candidate.citationMetadata, isNull);
      expect(candidate.groundingMetadata, isNull);
      expect(candidate.urlContextMetadata, isNull);
      expect(candidate.raw['finishReason'], 5);
      expect(candidate.raw['safetyRatings'], 'x');
    });

    test('a safety rating with wrong types', () {
      final SafetyRating rating = _rating(<String, Object?>{
        'category': 5,
        'probability': 5,
        'severity': <Object?>[],
        'probabilityScore': '0.5',
        'severityScore': true,
        'blocked': 'yes',
      });
      expect(rating.category, HarmCategory.unknown);
      expect(rating.probability, isNull);
      expect(rating.severity, isNull);
      expect(rating.probabilityScore, isNull);
      expect(rating.severityScore, isNull);
      expect(rating.blocked, isNull);
    });

    test('an item of a list that is not an object is skipped', () {
      final PromptFeedback feedback = _response(<String, Object?>{
        'promptFeedback': <String, Object?>{
          'safetyRatings': <Object?>[
            1,
            'x',
            <String, Object?>{'category': 'HARM_CATEGORY_HARASSMENT'},
          ],
        },
      }).promptFeedback!;
      expect(feedback.safetyRatings, hasLength(1));
      expect(feedback.safetyRatings.single.category, HarmCategory.harassment);
    });
  });

  group('enums', () {
    const Map<String, FinishReason> finishReasons = <String, FinishReason>{
      'STOP': FinishReason.stop,
      'MAX_TOKENS': FinishReason.maxTokens,
      'SAFETY': FinishReason.safety,
      'RECITATION': FinishReason.recitation,
      'OTHER': FinishReason.other,
      'BLOCKLIST': FinishReason.blocklist,
      'PROHIBITED_CONTENT': FinishReason.prohibitedContent,
      'SPII': FinishReason.spii,
      'MALFORMED_FUNCTION_CALL': FinishReason.malformedFunctionCall,
      'IMAGE_SAFETY': FinishReason.imageSafety,
      'IMAGE_PROHIBITED_CONTENT': FinishReason.imageProhibitedContent,
      'IMAGE_OTHER': FinishReason.imageOther,
      'NO_IMAGE': FinishReason.noImage,
      'IMAGE_RECITATION': FinishReason.imageRecitation,
      'LANGUAGE': FinishReason.language,
      'UNEXPECTED_TOOL_CALL': FinishReason.unexpectedToolCall,
      'TOO_MANY_TOOL_CALLS': FinishReason.tooManyToolCalls,
      'MISSING_THOUGHT_SIGNATURE': FinishReason.missingThoughtSignature,
      'MALFORMED_RESPONSE': FinishReason.malformedResponse,
    };
    finishReasons.forEach((String wire, FinishReason expected) {
      test('finish reason $wire', () {
        expect(
          _candidate(<String, Object?>{'finishReason': wire}).finishReason,
          expected,
        );
      });
    });
    test('every finish reason but unknown has a wire string above', () {
      expect(
        finishReasons.values.toSet(),
        FinishReason.values.toSet()..remove(FinishReason.unknown),
      );
    });
    for (final String wire in <String>['NEW_REASON', 'stop', '', 'Stop ']) {
      test('the finish reason "$wire" is unknown', () {
        expect(
          _candidate(<String, Object?>{'finishReason': wire}).finishReason,
          FinishReason.unknown,
        );
      });
    }

    test('block reasons', () {
      const Map<String, BlockReason> table = <String, BlockReason>{
        'SAFETY': BlockReason.safety,
        'OTHER': BlockReason.other,
        'BLOCKLIST': BlockReason.blocklist,
        'PROHIBITED_CONTENT': BlockReason.prohibitedContent,
        'NEW_REASON': BlockReason.unknown,
        'BLOCKED_REASON_UNSPECIFIED': BlockReason.unknown,
      };
      table.forEach((String wire, BlockReason expected) {
        expect(
          _response(<String, Object?>{
            'promptFeedback': <String, Object?>{'blockReason': wire},
          }).promptFeedback!.blockReason,
          expected,
          reason: wire,
        );
      });
      expect(
        _response(<String, Object?>{
          'promptFeedback': <String, Object?>{'blockReason': 5},
        }).promptFeedback!.blockReason,
        isNull,
      );
    });

    test('harm probabilities and severities', () {
      const Map<String, HarmProbability> probabilities =
          <String, HarmProbability>{
            'NEGLIGIBLE': HarmProbability.negligible,
            'LOW': HarmProbability.low,
            'MEDIUM': HarmProbability.medium,
            'HIGH': HarmProbability.high,
            'HARM_PROBABILITY_UNSPECIFIED': HarmProbability.unknown,
          };
      probabilities.forEach((String wire, HarmProbability expected) {
        expect(
          _rating(<String, Object?>{'probability': wire}).probability,
          expected,
          reason: wire,
        );
      });
      const Map<String, HarmSeverity> severities = <String, HarmSeverity>{
        'HARM_SEVERITY_NEGLIGIBLE': HarmSeverity.negligible,
        'HARM_SEVERITY_LOW': HarmSeverity.low,
        'HARM_SEVERITY_MEDIUM': HarmSeverity.medium,
        'HARM_SEVERITY_HIGH': HarmSeverity.high,
        'HARM_SEVERITY_UNSUPPORTED': HarmSeverity.unsupported,
        'LOW': HarmSeverity.unknown,
      };
      severities.forEach((String wire, HarmSeverity expected) {
        expect(
          _rating(<String, Object?>{'severity': wire}).severity,
          expected,
          reason: wire,
        );
      });
    });

    test('harm categories', () {
      const Map<String, HarmCategory> categories = <String, HarmCategory>{
        'HARM_CATEGORY_HARASSMENT': HarmCategory.harassment,
        'HARM_CATEGORY_HATE_SPEECH': HarmCategory.hateSpeech,
        'HARM_CATEGORY_SEXUALLY_EXPLICIT': HarmCategory.sexuallyExplicit,
        'HARM_CATEGORY_DANGEROUS_CONTENT': HarmCategory.dangerousContent,
        'HARM_CATEGORY_CIVIC_INTEGRITY': HarmCategory.unknown,
      };
      categories.forEach((String wire, HarmCategory expected) {
        expect(
          _rating(<String, Object?>{'category': wire}).category,
          expected,
          reason: wire,
        );
      });
      expect(_rating(<String, Object?>{}).category, HarmCategory.unknown);
    });

    test('modalities', () {
      const Map<String, Modality> table = <String, Modality>{
        'MODALITY_UNSPECIFIED': Modality.unspecified,
        'TEXT': Modality.text,
        'IMAGE': Modality.image,
        'VIDEO': Modality.video,
        'AUDIO': Modality.audio,
        'DOCUMENT': Modality.document,
        'HOLOGRAM': Modality.unknown,
      };
      table.forEach((String wire, Modality expected) {
        final UsageMetadata usage = _usage(<String, Object?>{
          'promptTokensDetails': <Object?>[
            <String, Object?>{'modality': wire, 'tokenCount': 1},
          ],
        });
        expect(
          usage.promptTokensDetails.single.modality,
          expected,
          reason: wire,
        );
      });
      final UsageMetadata usage = _usage(<String, Object?>{
        'promptTokensDetails': <Object?>[
          <String, Object?>{'tokenCount': 4},
          <String, Object?>{'modality': 5, 'tokenCount': 'x'},
          'x',
        ],
      });
      expect(usage.promptTokensDetails, hasLength(2));
      expect(usage.promptTokensDetails[0].modality, Modality.unspecified);
      expect(usage.promptTokensDetails[0].tokenCount, 4);
      expect(usage.promptTokensDetails[1].modality, Modality.unspecified);
      expect(usage.promptTokensDetails[1].tokenCount, 0);
    });

    test('URL retrieval statuses', () {
      const Map<String, UrlRetrievalStatus> table =
          <String, UrlRetrievalStatus>{
            'URL_RETRIEVAL_STATUS_UNSPECIFIED': UrlRetrievalStatus.unspecified,
            'URL_RETRIEVAL_STATUS_SUCCESS': UrlRetrievalStatus.success,
            'URL_RETRIEVAL_STATUS_ERROR': UrlRetrievalStatus.error,
            'URL_RETRIEVAL_STATUS_PAYWALL': UrlRetrievalStatus.paywall,
            'URL_RETRIEVAL_STATUS_UNSAFE': UrlRetrievalStatus.unsafe,
            'SOMETHING_ELSE': UrlRetrievalStatus.unknown,
          };
      table.forEach((String wire, UrlRetrievalStatus expected) {
        final Candidate candidate = _candidate(<String, Object?>{
          'urlContextMetadata': <String, Object?>{
            'urlMetadata': <Object?>[
              <String, Object?>{
                'retrievedUrl': 'https://example.com',
                'urlRetrievalStatus': wire,
              },
            ],
          },
        });
        final UrlMetadata metadata =
            candidate.urlContextMetadata!.urlMetadata.single;
        expect(metadata.retrievedUrl, 'https://example.com');
        expect(metadata.urlRetrievalStatus, expected, reason: wire);
      });
    });
  });

  group('parts', () {
    test('a part with no keys is dropped, one with any key is kept', () {
      final Content content = Content.fromJson(const <String, Object?>{
        'role': 'model',
        'parts': <Object?>[
          <String, Object?>{},
          <String, Object?>{'text': 'a'},
          <String, Object?>{},
          <String, Object?>{'thought': true},
        ],
      });
      expect(content.parts, hasLength(2));
      expect(content.parts[0], isA<TextPart>());
      expect(content.parts[1], isA<UnknownPart>());
      expect((content.parts[1] as UnknownPart).isThought, isTrue);
    });

    test('parts that are not objects are dropped', () {
      final Content content = Content.fromJson(const <String, Object?>{
        'parts': <Object?>[
          1,
          'a',
          null,
          <Object?>[],
          <String, Object?>{'text': 'a'},
        ],
      });
      expect(content.parts, hasLength(1));
    });

    test('an empty text is kept as a text part by the decoder', () {
      final Part part = _part(<String, Object?>{'text': ''});
      expect(part, isA<TextPart>());
      expect((part as TextPart).text, '');
    });

    test('an unknown part keeps its JSON and writes it back unchanged', () {
      final Map<String, Object?> json = _json(
        '{"somethingNew":{"x":[1,2]},"y":true}',
      );
      final Part part = _part(json);
      expect(part, isA<UnknownPart>());
      expect((part as UnknownPart).data, json);
      expect(part.toJson(), json);
    });

    test('the data of an unknown part cannot be changed', () {
      final UnknownPart part = _part(_json('{"a":1}')) as UnknownPart;
      expect(() => part.data['b'] = 2, throwsUnsupportedError);
    });

    test('valid base64 gives bytes', () {
      final InlineDataPart part =
          _part(_partsByKind['inlineData']!) as InlineDataPart;
      expect(part.mimeType, 'image/png');
      expect(part.bytes, Uint8List.fromList(<int>[1, 2, 3]));
    });

    for (final String data in <String>['not base64!!', '!!!!', '***', 'A']) {
      test('inline data "$data" is not base64: an unknown part', () {
        final Map<String, Object?> json = <String, Object?>{
          'inlineData': <String, Object?>{
            'mimeType': 'image/png',
            'data': data,
          },
        };
        final Part part = _part(json);
        expect(part, isA<UnknownPart>());
        expect(part.toJson(), json);
      });
    }

    test('a known key with the wrong shape is an unknown part', () {
      final List<Map<String, Object?>> wrong = <Map<String, Object?>>[
        <String, Object?>{'text': 5},
        <String, Object?>{'text': <Object?>[]},
        <String, Object?>{'inlineData': 'x'},
        <String, Object?>{
          'inlineData': <String, Object?>{'mimeType': 5, 'data': 'AQID'},
        },
        <String, Object?>{
          'inlineData': <String, Object?>{'mimeType': 'a/b'},
        },
        <String, Object?>{
          'fileData': <String, Object?>{'mimeType': 'a/b'},
        },
        <String, Object?>{
          'functionCall': <String, Object?>{'args': <String, Object?>{}},
        },
        <String, Object?>{
          'functionCall': <String, Object?>{'name': 5},
        },
        <String, Object?>{'functionResponse': <Object?>[]},
        <String, Object?>{'executableCode': 'print(1)'},
        <String, Object?>{'codeExecutionResult': 1},
      ];
      for (final Map<String, Object?> json in wrong) {
        final Part part = _part(json);
        expect(part, isA<UnknownPart>(), reason: '$json');
        expect(part.toJson(), json, reason: '$json');
      }
    });

    test('a text of the wrong type does not hide a later known key', () {
      final Part part = _part(<String, Object?>{
        'text': 5,
        'functionCall': <String, Object?>{
          'name': 'f',
          'args': <String, Object?>{},
        },
      });
      expect(part, isA<FunctionCall>());
      expect((part as FunctionCall).name, 'f');
    });

    test('function calls and responses with missing or wrong fields', () {
      final FunctionCall call =
          _part(_json('{"functionCall":{"name":"f"}}')) as FunctionCall;
      expect(call.args, isEmpty);
      expect(call.id, isNull);
      final FunctionCall odd =
          _part(_json('{"functionCall":{"name":"f","args":[1],"id":5}}'))
              as FunctionCall;
      expect(odd.args, isEmpty);
      expect(odd.id, isNull);
      final FunctionResponse response =
          _part(
                _json(
                  '{"functionResponse":{"name":"f","response":"x","id":"7"}}',
                ),
              )
              as FunctionResponse;
      expect(response.response, isEmpty);
      expect(response.id, '7');
    });

    test(
      'code parts with wrong field types keep the part and drop the field',
      () {
        final ExecutableCodePart code =
            _part(_json('{"executableCode":{"language":1,"code":"x"}}'))
                as ExecutableCodePart;
        expect(code.language, isNull);
        expect(code.code, 'x');
        final CodeExecutionResultPart result =
            _part(
                  _json(
                    '{"codeExecutionResult":{"outcome":"OUTCOME_OK","output":[]}}',
                  ),
                )
                as CodeExecutionResultPart;
        expect(result.outcome, CodeOutcome.ok);
        expect(result.output, isNull);
      },
    );

    group('thought fields', () {
      _partsByKind.forEach((String kind, Map<String, Object?> base) {
        test(
          '$kind: thought and thoughtSignature are read and written back',
          () {
            final Map<String, Object?> json = <String, Object?>{
              ...base,
              'thought': true,
              'thoughtSignature': 'sig-1',
            };
            final Part part = _part(json);
            expect(part.isThought, isTrue);
            expect(part.thoughtSignature, 'sig-1');
            expect(part.toJson(), json);
          },
        );

        test('$kind: without them nothing is written', () {
          final Part part = _part(base);
          expect(part.isThought, isFalse);
          expect(part.thoughtSignature, isNull);
          expect(part.toJson(), base);
          expect(part.toJson().containsKey('thought'), isFalse);
          expect(part.toJson().containsKey('thoughtSignature'), isFalse);
        });

        test('$kind: a signature alone, and thought false', () {
          final Part part = _part(<String, Object?>{
            ...base,
            'thought': false,
            'thoughtSignature': 'sig-2',
          });
          expect(part.isThought, isFalse);
          expect(part.thoughtSignature, 'sig-2');
          expect(part.toJson()['thoughtSignature'], 'sig-2');
          expect(
            part.toJson().containsKey('thought'),
            kind == 'an unknown part',
            reason: 'only an unknown part writes back what it was given',
          );
        });

        test('$kind: wrong types read as absent', () {
          final Part part = _part(<String, Object?>{
            ...base,
            'thought': 'yes',
            'thoughtSignature': 5,
          });
          expect(part.isThought, isFalse);
          expect(part.thoughtSignature, isNull);
        });
      });
    });

    test(
      'the text and the thought summary join the parts of the first candidate',
      () {
        final GenerateContentResponse response = _response(<String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'a', 'thought': true},
                  <String, Object?>{'text': 'b'},
                  <String, Object?>{'text': 'c', 'thought': true},
                  <String, Object?>{'text': 'd'},
                ],
              },
            },
            <String, Object?>{
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'other'},
                ],
              },
            },
          ],
        });
        expect(response.text, 'bd');
        expect(response.thoughtSummary, 'ac');
      },
    );
  });

  group('missing values', () {
    test('a candidate without an index gets its position', () {
      final GenerateContentResponse response = _response(<String, Object?>{
        'candidates': <Object?>[
          <String, Object?>{},
          <String, Object?>{'index': 5},
          <String, Object?>{},
        ],
      });
      expect(response.candidates.map((Candidate c) => c.index), <int>[0, 5, 2]);
    });

    test('a candidate without content has an empty model content', () {
      for (final Object? content in <Object?>[null, 'x', 5, <Object?>[]]) {
        final Candidate candidate = _candidate(<String, Object?>{
          'content': content,
        });
        expect(candidate.content.role, ContentRole.model);
        expect(candidate.content.parts, isEmpty);
      }
    });

    test('a content without a role has the role model', () {
      final Content content = Content.fromJson(const <String, Object?>{
        'parts': <Object?>[
          <String, Object?>{'text': 'a'},
        ],
      });
      expect(content.role, ContentRole.model);
      expect(content.parts, hasLength(1));
      expect(
        Content.fromJson(const <String, Object?>{'role': 5}).role,
        ContentRole.model,
      );
      expect(
        Content.fromJson(const <String, Object?>{'role': 'tool'}).role,
        ContentRole.model,
      );
      expect(
        Content.fromJson(const <String, Object?>{'role': 'user'}).role,
        ContentRole.user,
      );
      expect(
        Content.fromJson(const <String, Object?>{'parts': 'x'}).parts,
        isEmpty,
      );
    });

    test('nothing is invented for the other fields', () {
      final Candidate candidate = _candidate(<String, Object?>{});
      expect(candidate.finishReason, isNull);
      expect(candidate.finishMessage, isNull);
      expect(candidate.safetyRatings, isEmpty);
      expect(candidate.citationMetadata, isNull);
      expect(candidate.groundingMetadata, isNull);
      expect(candidate.urlContextMetadata, isNull);
      final GenerateContentResponse response = _response(<String, Object?>{});
      expect(response.candidates, isEmpty);
      expect(response.promptFeedback, isNull);
      expect(response.usageMetadata, isNull);
    });
  });

  group('numbers', () {
    test('counts are integers from 0 to 2^31 - 1', () {
      final UsageMetadata usage = _usage(<String, Object?>{
        'promptTokenCount': 2147483647,
        'candidatesTokenCount': 2147483648,
        'totalTokenCount': -1,
        'thoughtsTokenCount': 1.5,
        'toolUsePromptTokenCount': 0,
        'cachedContentTokenCount': 7.0,
      });
      expect(usage.promptTokenCount, 2147483647);
      expect(usage.candidatesTokenCount, isNull);
      expect(usage.totalTokenCount, isNull);
      expect(usage.thoughtsTokenCount, isNull);
      expect(usage.toolUsePromptTokenCount, 0);
      expect(usage.cachedContentTokenCount, 7);
    });

    test('counts of another type are absent', () {
      final UsageMetadata usage = _usage(<String, Object?>{
        'promptTokenCount': true,
        'candidatesTokenCount': <Object?>[],
        'totalTokenCount': double.nan,
        'thoughtsTokenCount': double.infinity,
        'toolUsePromptTokenCount': null,
        'cachedContentTokenCount': 'many',
      });
      expect(usage.promptTokenCount, isNull);
      expect(usage.candidatesTokenCount, isNull);
      expect(usage.totalTokenCount, isNull);
      expect(usage.thoughtsTokenCount, isNull);
      expect(usage.toolUsePromptTokenCount, isNull);
      expect(usage.cachedContentTokenCount, isNull);
    });

    test('an index outside the range is the position', () {
      for (final Object? index in <Object?>[-1, 2147483648, 1.5, 'x', true]) {
        final GenerateContentResponse response = _response(<String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{},
            <String, Object?>{'index': index},
          ],
        });
        expect(response.candidates[1].index, 1, reason: '$index');
      }
    });

    test('scores are finite numbers', () {
      final SafetyRating rating = _rating(<String, Object?>{
        'probabilityScore': 1,
        'severityScore': 0.25,
      });
      expect(rating.probabilityScore, 1.0);
      expect(rating.severityScore, 0.25);
      for (final double bad in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        final SafetyRating other = _rating(<String, Object?>{
          'probabilityScore': bad,
          'severityScore': bad,
        });
        expect(other.probabilityScore, isNull);
        expect(other.severityScore, isNull);
      }
    });

    test('a negative score is a score', () {
      expect(
        _rating(<String, Object?>{'probabilityScore': -0.5}).probabilityScore,
        -0.5,
      );
    });

    test('the total of a token count', () {
      expect(
        CountTokensResponse.fromJson(_json('{"totalTokens":12}')).totalTokens,
        12,
      );
      expect(CountTokensResponse.fromJson(_json('{}')).totalTokens, 0);
      expect(
        CountTokensResponse.fromJson(_json('{"totalTokens":"x"}')).totalTokens,
        0,
      );
      expect(
        CountTokensResponse.fromJson(_json('{"totalTokens":-3}')).totalTokens,
        0,
      );
      expect(
        CountTokensResponse.fromJson(
          _json(
            '{"totalTokens":3,"promptTokensDetails":[{"modality":"TEXT","tokenCount":3}]}',
          ),
        ).promptTokensDetails.single.modality,
        Modality.text,
      );
    });
  });

  group('citations', () {
    ({int year, int month, int day})? date(Object? publicationDate) {
      final Candidate candidate = _candidate(<String, Object?>{
        'citationMetadata': <String, Object?>{
          'citations': <Object?>[
            <String, Object?>{'publicationDate': publicationDate},
          ],
        },
      });
      return candidate.citationMetadata!.citations.single.publicationDate;
    }

    test('a date with all three fields in range', () {
      expect(date(_json('{"year":2024,"month":2,"day":29}')), (
        year: 2024,
        month: 2,
        day: 29,
      ));
      expect(date(_json('{"year":1,"month":1,"day":1}')), (
        year: 1,
        month: 1,
        day: 1,
      ));
      expect(date(_json('{"year":9999,"month":12,"day":31}')), (
        year: 9999,
        month: 12,
        day: 31,
      ));
    });

    final Map<String, Object?> outOfRange = <String, Object?>{
      'a missing year': _json('{"month":1,"day":1}'),
      'a missing month': _json('{"year":2024,"day":1}'),
      'a missing day': _json('{"year":2024,"month":1}'),
      'year 0': _json('{"year":0,"month":1,"day":1}'),
      'year 10000': _json('{"year":10000,"month":1,"day":1}'),
      'month 0': _json('{"year":2024,"month":0,"day":1}'),
      'month 13': _json('{"year":2024,"month":13,"day":1}'),
      'day 0': _json('{"year":2024,"month":1,"day":0}'),
      'day 32': _json('{"year":2024,"month":1,"day":32}'),
      'a negative day': _json('{"year":2024,"month":1,"day":-1}'),
      'a fractional year': _json('{"year":2024.5,"month":1,"day":1}'),
      'a boolean year': _json('{"year":true,"month":1,"day":1}'),
      'an empty date': _json('{}'),
      'a date that is not an object': 'yesterday',
      'a null date': null,
    };
    outOfRange.forEach((String name, Object? value) {
      test('$name gives no date', () {
        expect(date(value), isNull);
      });
    });

    test('the fields of a citation', () {
      final Candidate candidate = _candidate(<String, Object?>{
        'citationMetadata': _json(
          '{"citations":[{"startIndex":3,"endIndex":9,"uri":"https://example.com/a",'
          '"license":"MIT","title":"A title","publicationDate":{"year":2020,"month":5,"day":6}},'
          '{"startIndex":"x","uri":5},"skip"]}',
        ),
      });
      final List<Citation> citations = candidate.citationMetadata!.citations;
      expect(citations, hasLength(2));
      expect(citations[0].startIndex, 3);
      expect(citations[0].endIndex, 9);
      expect(citations[0].uri, 'https://example.com/a');
      expect(citations[0].license, 'MIT');
      expect(citations[0].title, 'A title');
      expect(citations[0].publicationDate, (year: 2020, month: 5, day: 6));
      expect(citations[1].startIndex, isNull);
      expect(citations[1].uri, isNull);
      expect(citations[1].raw['uri'], 5);
    });

    test('the decoder alone reads citations, not citationSources', () {
      final Candidate candidate = _candidate(<String, Object?>{
        'citationMetadata': _json(
          '{"citationSources":[{"uri":"https://example.com"}]}',
        ),
      });
      expect(candidate.citationMetadata, isNotNull);
      expect(candidate.citationMetadata!.citations, isEmpty);
    });
  });

  group('grounding and URL context', () {
    test('every field of the grounding metadata', () {
      final GroundingMetadata grounding = _candidate(<String, Object?>{
        'groundingMetadata': _json('''{
          "searchEntryPoint":{"renderedContent":"<div></div>"},
          "groundingChunks":[
            {"web":{"uri":"https://example.com","title":"T","domain":"example.com"}},
            {"maps":{"uri":"https://maps.example","title":"M","text":"x","placeId":"p1"}},
            {"web":"x"},
            "skip"
          ],
          "groundingSupports":[
            {"segment":{"partIndex":1,"startIndex":2,"endIndex":3,"text":"seg"},
             "groundingChunkIndices":[0,"x",2,-1,1.5]},
            {"segment":{}}
          ],
          "webSearchQueries":["a",5,"b"],
          "googleMapsWidgetContextToken":"token"
        }'''),
      }).groundingMetadata!;
      expect(grounding.searchEntryPointRenderedContent, '<div></div>');
      expect(grounding.groundingChunks, hasLength(3));
      expect(grounding.groundingChunks[0].web!.uri, 'https://example.com');
      expect(grounding.groundingChunks[0].web!.title, 'T');
      expect(grounding.groundingChunks[0].web!.domain, 'example.com');
      expect(grounding.groundingChunks[1].maps!.placeId, 'p1');
      expect(grounding.groundingChunks[1].maps!.text, 'x');
      expect(grounding.groundingChunks[2].web, isNull);
      expect(grounding.groundingSupports, hasLength(2));
      final GroundingSupport support = grounding.groundingSupports[0];
      expect(support.segment!.partIndex, 1);
      expect(support.segment!.startIndex, 2);
      expect(support.segment!.endIndex, 3);
      expect(support.segment!.text, 'seg');
      expect(support.groundingChunkIndices, <int>[0, 2]);
      final GroundingSegment empty = grounding.groundingSupports[1].segment!;
      expect(empty.partIndex, 0);
      expect(empty.text, '');
      expect(grounding.webSearchQueries, <String>['a', 'b']);
      expect(grounding.googleMapsWidgetContextToken, 'token');
    });

    test('an empty grounding metadata has empty lists', () {
      final GroundingMetadata grounding = _candidate(<String, Object?>{
        'groundingMetadata': <String, Object?>{},
      }).groundingMetadata!;
      expect(grounding.searchEntryPointRenderedContent, isNull);
      expect(grounding.groundingChunks, isEmpty);
      expect(grounding.groundingSupports, isEmpty);
      expect(grounding.webSearchQueries, isEmpty);
    });
  });

  group('raw and immutability', () {
    test('raw holds the decoded object, unknown fields included', () {
      final Map<String, Object?> json = _json(
        '{"candidates":[{"content":{"parts":[{"text":"a"}]},"newField":{"x":1}}],'
        '"modelVersion":"v9"}',
      );
      final GenerateContentResponse response = _response(json);
      expect(response.raw, json);
      expect(response.raw['modelVersion'], 'v9');
      expect(response.candidates.single.raw['newField'], <String, Object?>{
        'x': 1,
      });
    });

    test('raw and the lists cannot be changed', () {
      final GenerateContentResponse response = _response(
        _json(
          '{"candidates":[{"content":{"parts":[{"text":"a"}]},"safetyRatings":[{}]}],'
          '"promptFeedback":{"safetyRatings":[{}]},"usageMetadata":{"promptTokensDetails":[]}}',
        ),
      );
      expect(() => response.raw['x'] = 1, throwsUnsupportedError);
      expect(
        () => response.candidates.add(response.candidates.first),
        throwsUnsupportedError,
      );
      final Candidate candidate = response.candidates.single;
      expect(() => candidate.raw['x'] = 1, throwsUnsupportedError);
      expect(
        () => candidate.content.parts.add(const TextPart('b')),
        throwsUnsupportedError,
      );
      expect(() => candidate.safetyRatings.clear(), throwsUnsupportedError);
      expect(
        () => response.promptFeedback!.raw['x'] = 1,
        throwsUnsupportedError,
      );
      expect(
        () => response.usageMetadata!.promptTokensDetails.clear(),
        throwsUnsupportedError,
      );
    });
  });

  group('the whole call', () {
    for (final String body in <String>[
      '[]',
      '[{"candidates":[]}]',
      '"text"',
      '12',
      'null',
      'true',
      'not json',
      '{"candidates":',
      '',
    ]) {
      test(
        'a success body that is not an object is parse-failed: ${body.isEmpty ? '(empty)' : body}',
        () async {
          final _Rig rig = _Rig(body);
          addTearDown(rig.close);
          await expectLater(
            rig.model.generateContent(_prompt),
            throwsA(_code('parse-failed')),
          );
          await expectLater(
            rig.model.startChat().sendMessage(Content.text('x')),
            throwsA(_code('parse-failed')),
          );
        },
      );
    }

    test('a body with wrong types below the top level decodes', () async {
      final _Rig rig = _Rig(
        '{"candidates":[{"index":"x","finishReason":9,"content":{"role":5,'
        '"parts":[1,{},{"text":"ok"},{"mystery":1}]}},"skip"],'
        '"usageMetadata":{"totalTokenCount":"x"},"promptFeedback":[]}',
      );
      addTearDown(rig.close);
      final GenerateContentResponse response = await rig.model.generateContent(
        _prompt,
      );
      expect(response.candidates, hasLength(1));
      final Candidate candidate = response.candidates.single;
      expect(candidate.index, 0);
      expect(candidate.finishReason, isNull);
      expect(candidate.content.role, ContentRole.model);
      expect(candidate.content.parts, hasLength(2));
      expect(candidate.content.parts[1], isA<UnknownPart>());
      expect(response.text, 'ok');
      expect(response.usageMetadata!.totalTokenCount, isNull);
      expect(response.promptFeedback, isNull);
    });

    test('empty part dropped: a unary reply keeps its other parts', () async {
      final _Rig rig = _Rig(
        '{"candidates":[{"content":{"role":"model","parts":[{},{"text":"a"},{}]},'
        '"finishReason":"STOP"}]}',
      );
      addTearDown(rig.close);
      final GenerateContentResponse response = await rig.model.generateContent(
        _prompt,
      );
      expect(response.candidates.single.content.parts, hasLength(1));
      expect(response.text, 'a');
    });

    test('empty part dropped: a stream does not fail on it', () async {
      final _Rig rig = _Rig(
        'data: {"candidates":[{"content":{"role":"model","parts":[{},{"text":"a"}]}}]}\n\n'
        'data: {"candidates":[{"content":{"role":"model","parts":[{}]},"finishReason":"STOP"}]}\n\n',
        contentType: 'text/event-stream',
      );
      addTearDown(rig.close);
      final List<GenerateContentResponse> chunks = await rig.model
          .generateContentStream(_prompt)
          .toList();
      expect(chunks, hasLength(2));
      expect(chunks[0].candidates.single.content.parts, hasLength(1));
      expect(chunks[0].text, 'a');
      expect(chunks[1].candidates.single.content.parts, isEmpty);
      expect(chunks[1].candidates.single.finishReason, FinishReason.stop);
    });

    test(
      'an event that is not an object ends the stream with parse-failed after the chunks',
      () async {
        final _Rig rig = _Rig(
          'data: {"candidates":[{"content":{"parts":[{"text":"a"}]}}]}\n\n'
          'data: [1]\n\n',
          contentType: 'text/event-stream',
        );
        addTearDown(rig.close);
        await expectLater(
          rig.model.generateContentStream(_prompt),
          emitsInOrder(<Object>[
            isA<GenerateContentResponse>(),
            emitsError(_code('parse-failed')),
            emitsDone,
          ]),
        );
      },
    );

    test('an event with wrong types is a chunk, not an error', () async {
      final _Rig rig = _Rig(
        'data: {"candidates":"x","usageMetadata":5}\n\n'
        'data: {"candidates":[{"content":{"parts":[{"text":5}]}}]}\n\n',
        contentType: 'text/event-stream',
      );
      addTearDown(rig.close);
      final List<GenerateContentResponse> chunks = await rig.model
          .generateContentStream(_prompt)
          .toList();
      expect(chunks, hasLength(2));
      expect(chunks[0].candidates, isEmpty);
      expect(
        chunks[1].candidates.single.content.parts.single,
        isA<UnknownPart>(),
      );
    });
  });
}
