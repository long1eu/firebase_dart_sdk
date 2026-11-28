// The one place the two backends differ in responses (§5.4 "Backend mapping", §6 rows 7 and 15), and the
// aggregate of a stream (§5.5): last non-null value per field, role defaults to model, an empty text part
// carrying a thoughtSignature is kept, every candidate gets an index, and `raw`.
import 'dart:convert';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_ai_dart/src/aggregate.dart';
import 'package:firebase_ai_dart/src/backend.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const AIBackend _developerApi = AIBackend.googleAI();
const AIBackend _agentPlatform = AIBackend.agentPlatform('global');

Map<String, Object?> _json(String text) =>
    jsonDecode(text) as Map<String, Object?>;

GenerateContentResponse _decode(AIBackend backend, String text) =>
    decodeGenerateContentResponse(backend, _json(text));

GenerateContentResponse _aggregate(
  List<String> chunks, {
  AIBackend backend = _developerApi,
}) => aggregateResponses(<GenerateContentResponse>[
  for (final String chunk in chunks) _decode(backend, chunk),
]);

int _appCounter = 0;

final class _Rig {
  _Rig(
    String body, {
    String contentType = 'application/json',
    bool agent = false,
  }) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-api-key-marker',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'ai-mapping-${_appCounter++}',
    );
    final http.Client client = MockClient(
      (http.Request request) async => http.Response(
        body,
        200,
        headers: <String, String>{'content-type': contentType},
      ),
    );
    final Uri origin = Uri.parse('http://127.0.0.1:1');
    ai = agent
        ? FirebaseAI.agentPlatform(
            app: app,
            httpClient: client,
            serverOrigin: origin,
          )
        : FirebaseAI.googleAI(
            app: app,
            httpClient: client,
            serverOrigin: origin,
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

const String _ratingBody =
    '{"candidates":[{"content":{"parts":[{"text":"a"}]},"safetyRatings":['
    '{"category":"HARM_CATEGORY_HARASSMENT","probability":"NEGLIGIBLE"},'
    '{"category":"HARM_CATEGORY_HATE_SPEECH","probability":"LOW","probabilityScore":0.25,'
    '"severity":"HARM_SEVERITY_NEGLIGIBLE","severityScore":0,"blocked":false}]}],'
    '"promptFeedback":{"safetyRatings":[{"category":"HARM_CATEGORY_DANGEROUS_CONTENT",'
    '"probability":"NEGLIGIBLE"}]}}';

const String _citationBody =
    '{"candidates":[{"content":{"parts":[{"text":"a"}]},"citationMetadata":{"citationSources":['
    '{"startIndex":1,"endIndex":5,"uri":"https://example.com/a","license":"MIT"},'
    '{"uri":"https://example.com/b"}],"otherField":1}}]}';

void main() {
  group('missing severity is null', () {
    for (final (String, AIBackend) backend in <(String, AIBackend)>[
      ('Developer API', _developerApi),
      ('Agent Platform', _agentPlatform),
    ]) {
      test('${backend.$1}: absent severity fields are null, not invented', () {
        final GenerateContentResponse response = _decode(
          backend.$2,
          _ratingBody,
        );
        final SafetyRating absent = response.candidates.single.safetyRatings[0];
        expect(absent.category, HarmCategory.harassment);
        expect(absent.probability, HarmProbability.negligible);
        expect(absent.severity, isNull);
        expect(absent.severityScore, isNull);
        expect(absent.probabilityScore, isNull);
        expect(absent.blocked, isNull);
        final SafetyRating present =
            response.candidates.single.safetyRatings[1];
        expect(present.severity, HarmSeverity.negligible);
        expect(present.severityScore, 0.0);
        expect(present.probabilityScore, 0.25);
        expect(present.blocked, isFalse);
        final SafetyRating fromPrompt =
            response.promptFeedback!.safetyRatings.single;
        expect(fromPrompt.severity, isNull);
        expect(fromPrompt.severityScore, isNull);
        expect(fromPrompt.probabilityScore, isNull);
      });
    }

    test('the raw rating is left as the server sent it', () {
      final SafetyRating absent = _decode(
        _developerApi,
        _ratingBody,
      ).candidates.single.safetyRatings[0];
      expect(absent.raw, <String, Object?>{
        'category': 'HARM_CATEGORY_HARASSMENT',
        'probability': 'NEGLIGIBLE',
      });
    });

    test('a call on the Developer API gives the same', () async {
      final _Rig rig = _Rig(_ratingBody);
      addTearDown(rig.close);
      final GenerateContentResponse response = await rig.model.generateContent(
        _prompt,
      );
      final SafetyRating absent = response.candidates.single.safetyRatings[0];
      expect(absent.severity, isNull);
      expect(absent.severityScore, isNull);
    });
  });

  group('citationSources becomes citations on the Developer API only', () {
    test('the candidate has citations', () {
      final CitationMetadata metadata = _decode(
        _developerApi,
        _citationBody,
      ).candidates.single.citationMetadata!;
      expect(metadata.citations, hasLength(2));
      expect(metadata.citations[0].startIndex, 1);
      expect(metadata.citations[0].endIndex, 5);
      expect(metadata.citations[0].uri, 'https://example.com/a');
      expect(metadata.citations[0].license, 'MIT');
      expect(metadata.citations[1].uri, 'https://example.com/b');
    });

    test('the key is renamed in raw too, and nothing else is renamed', () {
      final GenerateContentResponse response = _decode(
        _developerApi,
        _citationBody,
      );
      final Map<String, Object?> candidate =
          (response.raw['candidates']! as List<Object?>).single!
              as Map<String, Object?>;
      final Map<String, Object?> metadata =
          candidate['citationMetadata']! as Map<String, Object?>;
      expect(metadata.containsKey('citationSources'), isFalse);
      expect(metadata['citations'], hasLength(2));
      expect(metadata['otherField'], 1);
      expect(candidate['content'], isNotNull);
      expect(response.candidates.single.citationMetadata!.raw['otherField'], 1);
    });

    test('Agent Platform responses are decoded as they are', () {
      final CitationMetadata metadata = _decode(
        _agentPlatform,
        _citationBody,
      ).candidates.single.citationMetadata!;
      expect(metadata.citations, isEmpty);
      expect(metadata.raw.containsKey('citationSources'), isTrue);
      final CitationMetadata plain = _decode(
        _agentPlatform,
        '{"candidates":[{"citationMetadata":{"citations":[{"uri":"https://example.com"}]}}]}',
      ).candidates.single.citationMetadata!;
      expect(plain.citations.single.uri, 'https://example.com');
    });

    test(
      'a Developer API response that already has citations is not changed',
      () {
        final CitationMetadata metadata = _decode(
          _developerApi,
          '{"candidates":[{"citationMetadata":{"citations":[{"uri":"https://example.com/new"}],'
          '"citationSources":[{"uri":"https://example.com/old"}]}}]}',
        ).candidates.single.citationMetadata!;
        expect(metadata.citations.single.uri, 'https://example.com/new');
        expect(metadata.raw.containsKey('citationSources'), isTrue);
      },
    );

    test('only candidates with citationSources are touched', () {
      final GenerateContentResponse response = _decode(
        _developerApi,
        '{"candidates":["skip",{"citationMetadata":"x"},{"content":{"parts":[{"text":"a"}]}},'
        '{"citationMetadata":{"citationSources":[{"uri":"https://example.com"}]}}]}',
      );
      expect(response.candidates, hasLength(3));
      expect(response.candidates[0].citationMetadata, isNull);
      expect(response.candidates[1].citationMetadata, isNull);
      expect(response.candidates[2].citationMetadata!.citations, hasLength(1));
      expect(_decode(_developerApi, '{"candidates":"x"}').candidates, isEmpty);
      expect(_decode(_developerApi, '{}').candidates, isEmpty);
    });

    test(
      'a call on the Developer API, unary and streamed, and one on Agent Platform',
      () async {
        final _Rig unary = _Rig(_citationBody);
        addTearDown(unary.close);
        final GenerateContentResponse response = await unary.model
            .generateContent(_prompt);
        expect(
          response.candidates.single.citationMetadata!.citations,
          hasLength(2),
        );

        final _Rig streamed = _Rig(
          'data: $_citationBody\n\n',
          contentType: 'text/event-stream',
        );
        addTearDown(streamed.close);
        final List<GenerateContentResponse> chunks = await streamed.model
            .generateContentStream(_prompt)
            .toList();
        expect(
          chunks.single.candidates.single.citationMetadata!.citations,
          hasLength(2),
        );

        final _Rig agent = _Rig(_citationBody, agent: true);
        addTearDown(agent.close);
        final GenerateContentResponse other = await agent.model.generateContent(
          _prompt,
        );
        expect(other.candidates.single.citationMetadata!.citations, isEmpty);
      },
    );
  });

  group('aggregate field table', () {
    group('last non-null value per field', () {
      final Map<String, (Object?, Object?)> fields =
          <String, (Object?, Object?)>{
            'finishReason': ('SAFETY', 'STOP'),
            'finishMessage': ('first', 'second'),
            'safetyRatings': (
              <Object?>[
                <String, Object?>{
                  'category': 'HARM_CATEGORY_HARASSMENT',
                  'probability': 'LOW',
                },
              ],
              <Object?>[
                <String, Object?>{
                  'category': 'HARM_CATEGORY_HATE_SPEECH',
                  'probability': 'HIGH',
                },
              ],
            ),
            'citationMetadata': (
              <String, Object?>{
                'citations': <Object?>[
                  <String, Object?>{'uri': 'https://example.com/1'},
                ],
              },
              <String, Object?>{
                'citations': <Object?>[
                  <String, Object?>{'uri': 'https://example.com/2'},
                ],
              },
            ),
            'groundingMetadata': (
              <String, Object?>{
                'webSearchQueries': <Object?>['one'],
              },
              <String, Object?>{
                'webSearchQueries': <Object?>['two'],
              },
            ),
          };
      fields.forEach((String field, (Object?, Object?) values) {
        test(field, () {
          final GenerateContentResponse aggregate = _aggregate(<String>[
            jsonEncode(<String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{field: values.$1},
              ],
            }),
            jsonEncode(<String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{field: values.$2},
              ],
            }),
            '{"candidates":[{}]}',
            jsonEncode(<String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{field: null},
              ],
            }),
          ]);
          expect(aggregate.candidates.single.raw[field], values.$2);
        });

        test('$field: a value that only an early chunk has is kept', () {
          final GenerateContentResponse aggregate = _aggregate(<String>[
            jsonEncode(<String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{field: values.$1},
              ],
            }),
            '{"candidates":[{"content":{"parts":[{"text":"x"}]}}]}',
          ]);
          expect(aggregate.candidates.single.raw[field], values.$1);
        });
      });

      test('the decoded fields follow', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"finishMessage":"m","safetyRatings":[{"category":"HARM_CATEGORY_HARASSMENT"}]}]}',
          '{"candidates":[{"finishReason":"MAX_TOKENS"}]}',
        ]);
        final Candidate candidate = aggregate.candidates.single;
        expect(candidate.finishReason, FinishReason.maxTokens);
        expect(candidate.finishMessage, 'm');
        expect(
          candidate.safetyRatings.single.category,
          HarmCategory.harassment,
        );
      });

      test('a field no chunk has stays absent', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
        ]).candidates.single;
        expect(candidate.finishReason, isNull);
        expect(candidate.raw.containsKey('finishReason'), isFalse);
        expect(candidate.raw.containsKey('urlContextMetadata'), isFalse);
      });
    });

    test(
      'urlContextMetadata is the first one with a non-empty urlMetadata list',
      () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"urlContextMetadata":{"urlMetadata":[]}}]}',
          '{"candidates":[{"urlContextMetadata":"x"}]}',
          '{"candidates":[{"urlContextMetadata":{"urlMetadata":[{"retrievedUrl":"https://example.com/1"}]}}]}',
          '{"candidates":[{"urlContextMetadata":{"urlMetadata":[{"retrievedUrl":"https://example.com/2"}]}}]}',
        ]).candidates.single;
        expect(
          candidate.urlContextMetadata!.urlMetadata.single.retrievedUrl,
          'https://example.com/1',
        );
      },
    );

    test('no urlContextMetadata with an entry means none', () {
      final Candidate candidate = _aggregate(<String>[
        '{"candidates":[{"urlContextMetadata":{"urlMetadata":[]}}]}',
      ]).candidates.single;
      expect(candidate.urlContextMetadata, isNull);
    });

    group('role', () {
      test('defaults to model, not user', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          '{"candidates":[{"content":{"parts":[{"text":"b"}]}}]}',
        ]).candidates.single;
        expect(candidate.content.role, 'model');
      });

      test('a candidate without content has the role model and no parts', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"finishReason":"STOP"}]}',
        ]).candidates.single;
        expect(candidate.content.role, 'model');
        expect(candidate.content.parts, isEmpty);
      });

      test('is the first one seen', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          '{"candidates":[{"content":{"role":"user","parts":[{"text":"b"}]}}]}',
          '{"candidates":[{"content":{"role":"model","parts":[{"text":"c"}]}}]}',
        ]).candidates.single;
        expect(candidate.content.role, 'user');
      });
    });

    group('parts', () {
      List<String> texts(Candidate candidate) => <String>[
        for (final Part part in candidate.content.parts)
          if (part is TextPart) part.text else '<other>',
      ];

      test('are concatenated in order and adjacent text parts are not merged', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"},{"text":"b"}]}}]}',
          '{"candidates":[{"content":{"parts":[{"functionCall":{"name":"f","args":{}}}]}}]}',
          '{"candidates":[{"content":{"parts":[{"text":"c"}]}}]}',
        ]).candidates.single;
        expect(texts(candidate), <String>['a', 'b', '<other>', 'c']);
      });

      test('an empty text part is skipped', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":""},{"text":"a"}]}}]}',
          '{"candidates":[{"content":{"parts":[{"text":""}]}}]}',
          '{"candidates":[{"content":{"parts":[{"text":"","thought":true}]}}]}',
        ]).candidates.single;
        expect(texts(candidate), <String>['a']);
      });

      test('an empty text part with a thoughtSignature is kept', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          '{"candidates":[{"content":{"parts":[{"text":"","thoughtSignature":"sig"}]}}]}',
        ]).candidates.single;
        expect(texts(candidate), <String>['a', '']);
        expect(
          (candidate.content.parts[1] as TextPart).thoughtSignature,
          'sig',
        );
      });

      test('other parts that are empty or odd are not skipped', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"a/b","data":""}},{"mystery":1}]}}]}',
        ]).candidates.single;
        expect(candidate.content.parts, hasLength(2));
      });

      test('a chunk without candidates adds none', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          '{"usageMetadata":{"totalTokenCount":3}}',
        ]);
        expect(texts(aggregate.candidates.single), <String>['a']);
        expect(aggregate.usageMetadata!.totalTokenCount, 3);
      });
    });

    group('candidates and indexes', () {
      test('every candidate gets an index', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}},{"index":1,"content":{"parts":[{"text":"b"}]}}]}',
          '{"candidates":[{"index":0,"content":{"parts":[{"text":"c"}]}}]}',
        ]);
        expect(aggregate.candidates.map((Candidate c) => c.index), <int>[0, 1]);
        final List<Object?> raw = aggregate.raw['candidates']! as List<Object?>;
        for (final Object? candidate in raw) {
          expect(
            (candidate! as Map<String, Object?>).containsKey('index'),
            isTrue,
          );
        }
      });

      test('chunks are grouped by index and listed in index order', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"index":1,"content":{"parts":[{"text":"b1"}]}}]}',
          '{"candidates":[{"index":0,"content":{"parts":[{"text":"a1"}]}},'
              '{"index":1,"content":{"parts":[{"text":"b2"}]}}]}',
          '{"candidates":[{"index":0,"content":{"parts":[{"text":"a2"}]}}]}',
        ]);
        expect(aggregate.candidates.map((Candidate c) => c.index), <int>[0, 1]);
        expect(
          aggregate.candidates[0].content.parts.map(
            (Part p) => (p as TextPart).text,
          ),
          <String>['a1', 'a2'],
        );
        expect(
          aggregate.candidates[1].content.parts.map(
            (Part p) => (p as TextPart).text,
          ),
          <String>['b1', 'b2'],
        );
      });

      test('a candidate that only has an index above 0 keeps it', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"index":2,"content":{"parts":[{"text":"x"}]}}]}',
        ]);
        expect(aggregate.candidates.single.index, 2);
      });

      test(
        'candidates that are not a list, and entries that are not objects, are ignored',
        () {
          final GenerateContentResponse aggregate = _aggregate(<String>[
            '{"candidates":"x"}',
            '{"candidates":[1,null,{"content":{"parts":[{"text":"a"}]}}]}',
          ]);
          expect(aggregate.candidates, hasLength(1));
        },
      );

      test('no candidate at all gives none', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"usageMetadata":{"totalTokenCount":1}}',
          '{"promptFeedback":{"blockReason":"SAFETY"}}',
        ]);
        expect(aggregate.candidates, isEmpty);
        expect(aggregate.promptFeedback!.blockReason, BlockReason.safety);
        expect(aggregate.usageMetadata!.totalTokenCount, 1);
      });
    });

    group('promptFeedback and usageMetadata', () {
      test('each is the last non-null one', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"promptFeedback":{"blockReasonMessage":"first"},"usageMetadata":{"totalTokenCount":1}}',
          '{"usageMetadata":{"totalTokenCount":5,"promptTokenCount":2}}',
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}],"promptFeedback":null,"usageMetadata":null}',
          '{"candidates":[{"content":{"parts":[{"text":"b"}]}}]}',
        ]);
        expect(aggregate.promptFeedback!.blockReasonMessage, 'first');
        expect(aggregate.usageMetadata!.totalTokenCount, 5);
        expect(aggregate.usageMetadata!.promptTokenCount, 2);
      });

      test('usage that arrives in a chunk with no candidate is kept', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]},"finishReason":"STOP"}]}',
          '{"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":4,"totalTokenCount":7}}',
        ]);
        expect(aggregate.usageMetadata!.totalTokenCount, 7);
        expect(aggregate.candidates.single.finishReason, FinishReason.stop);
      });

      test('absent ones stay absent', () {
        final GenerateContentResponse aggregate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
        ]);
        expect(aggregate.promptFeedback, isNull);
        expect(aggregate.usageMetadata, isNull);
        expect(aggregate.raw.containsKey('promptFeedback'), isFalse);
        expect(aggregate.raw.containsKey('usageMetadata'), isFalse);
      });
    });

    group('the aggregate raw', () {
      test(
        'is the last chunk with the merged candidates, promptFeedback and usageMetadata',
        () {
          final GenerateContentResponse aggregate = _aggregate(<String>[
            '{"candidates":[{"content":{"parts":[{"text":"a"}]},"earlyOnly":1}],"early":true,'
                '"usageMetadata":{"totalTokenCount":1},"promptFeedback":{"blockReasonMessage":"m"}}',
            '{"candidates":[{"content":{"parts":[{"text":"b"}]},"late":2,"finishReason":"STOP"}],'
                '"modelVersion":"v9"}',
          ]);
          expect(aggregate.raw['modelVersion'], 'v9');
          expect(
            aggregate.raw.containsKey('early'),
            isFalse,
            reason: 'unknown fields of earlier chunks are lost',
          );
          expect(
            (aggregate.raw['usageMetadata']!
                as Map<String, Object?>)['totalTokenCount'],
            1,
          );
          expect(
            (aggregate.raw['promptFeedback']!
                as Map<String, Object?>)['blockReasonMessage'],
            'm',
          );
          final Map<String, Object?> candidate =
              (aggregate.raw['candidates']! as List<Object?>).single!
                  as Map<String, Object?>;
          expect(candidate['late'], 2);
          expect(candidate.containsKey('earlyOnly'), isFalse);
          expect(candidate['finishReason'], 'STOP');
          expect(candidate['index'], 0);
          expect(candidate['content'], <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{'text': 'a'},
              <String, Object?>{'text': 'b'},
            ],
          });
          expect(aggregate.candidates.single.raw, candidate);
        },
      );

      test('the chunks are left as they were', () {
        final List<GenerateContentResponse> chunks = <GenerateContentResponse>[
          _decode(
            _developerApi,
            '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          ),
          _decode(
            _developerApi,
            '{"candidates":[{"content":{"parts":[{"text":"b"}]},"finishReason":"STOP"}],'
            '"usageMetadata":{"totalTokenCount":2}}',
          ),
        ];
        final Map<String, Object?> first =
            jsonDecode(jsonEncode(chunks[0].raw)) as Map<String, Object?>;
        final Map<String, Object?> second =
            jsonDecode(jsonEncode(chunks[1].raw)) as Map<String, Object?>;
        aggregateResponses(chunks);
        expect(chunks[0].raw, first);
        expect(chunks[1].raw, second);
        expect(chunks[0].candidates.single.content.parts, hasLength(1));
      });

      test('the citations of the Developer API survive aggregation', () {
        final Candidate candidate = _aggregate(<String>[
          '{"candidates":[{"content":{"parts":[{"text":"a"}]}}]}',
          _citationBody,
        ]).candidates.single;
        expect(candidate.citationMetadata!.citations, hasLength(2));
      });
    });

    test(
      'a stream and a chat send the aggregate into the history: the same rules',
      () async {
        final _Rig rig = _Rig(
          'data: {"candidates":[{"content":{"parts":[{"text":"a"},{"text":""}]}}]}\n\n'
          'data: {"candidates":[{"content":{"parts":[{"text":""},{"text":"b"}]},"finishReason":"STOP"}]}\n\n',
          contentType: 'text/event-stream',
        );
        addTearDown(rig.close);
        final ChatSession chat = rig.model.startChat();
        await chat.sendMessageStream(Content.text('hi')).toList();
        expect(chat.history, hasLength(2));
        expect(chat.history[1].role, 'model');
        expect(
          chat.history[1].parts.map((Part p) => (p as TextPart).text),
          <String>['a', 'b'],
          reason: 'text parts are not merged and empty ones are skipped',
        );
      },
    );
  });
}
