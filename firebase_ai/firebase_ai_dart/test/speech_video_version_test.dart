// The typed fields added after 0.1.0: `modelVersion` on a response, `speechMetadata` on a text part,
// `videoMetadata` on an inline-data or file-data part, and the multi-speaker speech configuration.
// The fixtures follow the shapes the Gemini Developer API and Agent Platform return.
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_ai_dart/src/aggregate.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _model = 'gemini-2.5-flash';

/// A unary answer of the Gemini Developer API.
const String _developerApiAnswer = '''
{
  "candidates": [
    {
      "content": {"parts": [{"text": "Hello."}], "role": "model"},
      "finishReason": "STOP",
      "index": 0
    }
  ],
  "usageMetadata": {
    "promptTokenCount": 3,
    "candidatesTokenCount": 2,
    "totalTokenCount": 5,
    "promptTokensDetails": [{"modality": "TEXT", "tokenCount": 3}]
  },
  "modelVersion": "gemini-2.5-flash",
  "responseId": "mPdCaJ2kB7SxqtsPh9rP2Ac"
}
''';

/// A unary answer of Agent Platform.
const String _agentPlatformAnswer = '''
{
  "candidates": [
    {
      "content": {"role": "model", "parts": [{"text": "Hello."}]},
      "finishReason": "STOP",
      "avgLogprobs": -0.21
    }
  ],
  "usageMetadata": {
    "promptTokenCount": 3,
    "candidatesTokenCount": 2,
    "totalTokenCount": 5,
    "trafficType": "ON_DEMAND"
  },
  "modelVersion": "gemini-2.5-flash-001",
  "createTime": "2026-11-28T10:00:00.123456Z",
  "responseId": "xPdCaKOhD5-Hm9sP5aSm6AE"
}
''';

Map<String, Object?> _json(String text) =>
    jsonDecode(text) as Map<String, Object?>;

Part _part(Map<String, Object?> json) => Content.fromJson(<String, Object?>{
  'role': 'model',
  'parts': <Object?>[json],
}).parts.single;

FakeServer _server({Map<String, Object?>? answer, List<Object?>? events}) =>
    FakeServer(
      handler: routes(<String, ScriptedAnswer Function()>{
        '$_model:generateContent': () => ScriptedAnswer.json(
          answer ?? generateResponseJson(text: 'ok', finishReason: 'STOP'),
        ),
        '$_model:streamGenerateContent': () => sseBody(
          events ??
              <Object?>[generateResponseJson(text: 'ok', finishReason: 'STOP')],
        ),
        '$_model:countTokens': () =>
            ScriptedAnswer.json(<String, Object?>{'totalTokens': 3}),
      }),
    );

/// The body of each request [env] recorded, with the Developer API count body unwrapped.
List<Map<String, Object?>> _bodies(AiTestEnv env) => <Map<String, Object?>>[
  for (final RecordedRequest request in env.server.requests)
    switch (request.json! as Map<String, Object?>) {
      {'generateContentRequest': final Map<String, Object?> nested} => nested,
      final Map<String, Object?> body => body,
    },
];

void main() {
  group('modelVersion', () {
    test('Developer API answer', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        _json(_developerApiAnswer),
      );
      expect(response.modelVersion, 'gemini-2.5-flash');
      expect(response.text, 'Hello.');
      expect(response.raw['responseId'], 'mPdCaJ2kB7SxqtsPh9rP2Ac');
    });

    test('Agent Platform answer; its other unknown fields stay in raw', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        _json(_agentPlatformAnswer),
      );
      expect(response.modelVersion, 'gemini-2.5-flash-001');
      expect(response.raw['createTime'], '2026-11-28T10:00:00.123456Z');
      expect(response.raw['modelVersion'], 'gemini-2.5-flash-001');
      expect(response.candidates.single.raw['avgLogprobs'], -0.21);
    });

    test('absent is null, as on Android', () {
      expect(
        GenerateContentResponse.fromJson(
          const <String, Object?>{},
        ).modelVersion,
        isNull,
      );
    });

    for (final Object? wrong in <Object?>[
      null,
      7,
      true,
      <Object?>['v'],
      <String, Object?>{'v': 1},
    ]) {
      test('a ${wrong.runtimeType} is null and stays in raw', () {
        final GenerateContentResponse response =
            GenerateContentResponse.fromJson(<String, Object?>{
              'modelVersion': wrong,
            });
        expect(response.modelVersion, isNull);
        expect(response.raw['modelVersion'], wrong);
      });
    }

    test('through generateContent on both backends', () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (RecordedRequest request) => ScriptedAnswer.json(
            _json(
              request.url.path.contains('/locations/')
                  ? _agentPlatformAnswer
                  : _developerApiAnswer,
            ),
          ),
        ),
      );
      final GenerateContentResponse developer = await env
          .googleAI()
          .generativeModel(model: _model)
          .generateContent(<Content>[Content.text('hi')]);
      final GenerateContentResponse agent = await env
          .agentPlatform()
          .generativeModel(model: _model)
          .generateContent(<Content>[Content.text('hi')]);
      expect(developer.modelVersion, 'gemini-2.5-flash');
      expect(agent.modelVersion, 'gemini-2.5-flash-001');
    });

    test(
      'a stream: each chunk has its own, the aggregate the last one',
      () async {
        Map<String, Object?> chunk(
          String text,
          String? version, {
          String? finishReason,
        }) => <String, Object?>{
          ...generateResponseJson(text: text, finishReason: finishReason),
          'modelVersion': ?version,
        };
        final AiTestEnv env = AiTestEnv(
          server: _server(
            events: <Object?>[
              chunk('a', 'gemini-2.5-flash'),
              chunk('b', 'gemini-2.5-flash-002'),
              chunk('c', null, finishReason: 'STOP'),
            ],
          ),
        );
        final GenerativeModel model = env.googleAI().generativeModel(
          model: _model,
        );
        final List<GenerateContentResponse> chunks = await model
            .generateContentStream(<Content>[Content.text('hi')])
            .toList();
        expect(
          chunks.map((GenerateContentResponse r) => r.modelVersion),
          <String?>['gemini-2.5-flash', 'gemini-2.5-flash-002', null],
        );
        final ChatSession chat = model.startChat();
        await chat.sendMessageStream(Content.text('hi')).toList();
        expect(chat.history, hasLength(2));
      },
    );
  });

  group('modelVersion in a stream aggregate', () {
    GenerateContentResponse chunk(Object? version, {bool present = true}) =>
        GenerateContentResponse.fromJson(<String, Object?>{
          ...generateResponseJson(text: 'x'),
          if (present) 'modelVersion': version,
        });

    test('chunks v1, v2, none: the aggregate has v2', () {
      final GenerateContentResponse aggregate = aggregateResponses(
        <GenerateContentResponse>[
          chunk('v1'),
          chunk('v2'),
          chunk(null, present: false),
        ],
      );
      expect(aggregate.modelVersion, 'v2');
      expect(aggregate.raw['modelVersion'], 'v2');
    });

    for (final Object? wrong in <Object?>[
      null,
      7,
      true,
      <Object?>['v3'],
    ]) {
      test('a later ${jsonEncode(wrong)} does not replace v1', () {
        final GenerateContentResponse aggregate = aggregateResponses(
          <GenerateContentResponse>[chunk('v1'), chunk(wrong)],
        );
        expect(aggregate.modelVersion, 'v1');
      });
    }

    test('no chunk has one: null, and absent from raw', () {
      final GenerateContentResponse aggregate = aggregateResponses(
        <GenerateContentResponse>[chunk(null, present: false), chunk(5)],
      );
      expect(aggregate.modelVersion, isNull);
      expect(aggregate.raw.containsKey('modelVersion'), isFalse);
    });

    test("a failed stream's partial answer carries it", () async {
      final AiTestEnv env = AiTestEnv(
        server: FakeServer(
          handler: (RecordedRequest request) => sseBody(<Object?>[
            <String, Object?>{
              ...generateResponseJson(text: 'a'),
              'modelVersion': 'v1',
            },
            <String, Object?>{
              ...generateResponseJson(text: 'b'),
              'modelVersion': 'v2',
            },
            generateResponseJson(text: 'c'),
          ], bodyError: http.ClientException('network down')),
        ),
      );
      final GenerativeModel model = env.googleAI().generativeModel(
        model: _model,
      );
      try {
        await model.generateContentStream(<Content>[
          Content.text('hi'),
        ]).toList();
        fail('expected a FirebaseAIException');
      } on FirebaseAIException catch (error) {
        expect(error.code, 'unavailable');
        expect(error.response?.text, 'abc');
        expect(error.response?.modelVersion, 'v2');
      }
    });
  });

  group('speechMetadata on a text part', () {
    test('written with both fields, one field, or none', () {
      expect(
        const TextPart(
          'Hello there.',
          speechMetadata: SpeechMetadata(speaker: 'Joe', style: 'cheerful'),
        ).toJson(),
        <String, Object?>{
          'text': 'Hello there.',
          'speechMetadata': <String, Object?>{
            'speaker': 'Joe',
            'style': 'cheerful',
          },
        },
      );
      expect(
        const TextPart(
          'Hi.',
          speechMetadata: SpeechMetadata(speaker: 'Jane'),
        ).toJson(),
        <String, Object?>{
          'text': 'Hi.',
          'speechMetadata': <String, Object?>{'speaker': 'Jane'},
        },
      );
      expect(
        const TextPart('Hi.', speechMetadata: SpeechMetadata()).toJson(),
        <String, Object?>{'text': 'Hi.', 'speechMetadata': <String, Object?>{}},
      );
      expect(const TextPart('Hi.').toJson(), <String, Object?>{'text': 'Hi.'});
    });

    test('next to the thought fields', () {
      expect(
        const TextPart(
          'x',
          speechMetadata: SpeechMetadata(style: 'calm'),
          isThought: true,
          thoughtSignature: 'sig',
        ).toJson(),
        <String, Object?>{
          'text': 'x',
          'thought': true,
          'thoughtSignature': 'sig',
          'speechMetadata': <String, Object?>{'style': 'calm'},
        },
      );
    });

    test('read and written back unchanged', () {
      final Map<String, Object?> json = <String, Object?>{
        'text': 'Hello there.',
        'speechMetadata': <String, Object?>{
          'speaker': 'Joe',
          'style': 'cheerful',
        },
      };
      final TextPart part = _part(json) as TextPart;
      expect(part.speechMetadata?.speaker, 'Joe');
      expect(part.speechMetadata?.style, 'cheerful');
      expect(part.toJson(), json);
    });

    test('a field of the wrong type is null; extra fields are ignored', () {
      final TextPart part =
          _part(<String, Object?>{
                'text': 'x',
                'speechMetadata': <String, Object?>{
                  'speaker': 3,
                  'style': 'calm',
                  'somethingNew': true,
                },
              })
              as TextPart;
      expect(part.speechMetadata?.speaker, isNull);
      expect(part.speechMetadata?.style, 'calm');
    });

    for (final Object? wrong in <Object?>[null, 'Joe', 1, <Object?>[]]) {
      test('a ${wrong.runtimeType} speechMetadata is null; the text stays', () {
        final Part part = _part(<String, Object?>{
          'text': 'x',
          'speechMetadata': wrong,
        });
        expect(part, isA<TextPart>());
        expect((part as TextPart).text, 'x');
        expect(part.speechMetadata, isNull);
      });
    }

    test('the response keeps the whole part in raw', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        const <String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{
                    'text': 'x',
                    'speechMetadata': <String, Object?>{
                      'speaker': 'Joe',
                      'pitch': 'low',
                    },
                  },
                ],
              },
            },
          ],
        },
      );
      expect(response.text, 'x');
      final Map<String, Object?> candidate =
          (response.raw['candidates']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(jsonEncode(candidate['content']), contains('"pitch":"low"'));
    });

    test('sent on both backends, also by countTokens', () async {
      final AiTestEnv env = AiTestEnv(server: _server());
      final List<Content> prompt = <Content>[
        Content.multi(const <Part>[
          TextPart('Hi Jane.', speechMetadata: SpeechMetadata(speaker: 'Joe')),
          TextPart(
            'Hi Joe!',
            speechMetadata: SpeechMetadata(speaker: 'Jane', style: 'excited'),
          ),
        ]),
      ];
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(model: _model);
        await model.generateContent(prompt);
        await model.countTokens(prompt);
      }
      final List<Map<String, Object?>> bodies = _bodies(env);
      expect(bodies, hasLength(4));
      for (final Map<String, Object?> body in bodies) {
        final Map<String, Object?> content =
            (body['contents']! as List<Object?>).single!
                as Map<String, Object?>;
        expect(content['parts'], <Object?>[
          <String, Object?>{
            'text': 'Hi Jane.',
            'speechMetadata': <String, Object?>{'speaker': 'Joe'},
          },
          <String, Object?>{
            'text': 'Hi Joe!',
            'speechMetadata': <String, Object?>{
              'speaker': 'Jane',
              'style': 'excited',
            },
          },
        ]);
      }
    });
  });

  group('videoMetadata', () {
    final Uint8List bytes = Uint8List.fromList(<int>[0, 1, 2]);

    test('offsets are written as protobuf durations', () {
      final Map<Duration, String> table = <Duration, String>{
        Duration.zero: '0s',
        const Duration(seconds: 1250): '1250s',
        const Duration(milliseconds: 1500): '1.500s',
        const Duration(microseconds: 1): '0.000001s',
        const Duration(microseconds: 2500001): '2.500001s',
        const Duration(minutes: 2, seconds: 3): '123s',
        -const Duration(milliseconds: 250): '-0.250s',
      };
      for (final MapEntry<Duration, String> entry in table.entries) {
        expect(
          VideoMetadata(startOffset: entry.key).toJson(),
          <String, Object?>{'startOffset': entry.value},
          reason: '${entry.key}',
        );
      }
    });

    test('on an inline-data part', () {
      expect(
        InlineDataPart(
          'video/mp4',
          bytes,
          videoMetadata: const VideoMetadata(
            startOffset: Duration(seconds: 10),
            endOffset: Duration(seconds: 20),
          ),
        ).toJson(),
        <String, Object?>{
          'inlineData': <String, Object?>{
            'mimeType': 'video/mp4',
            'data': 'AAEC',
          },
          'videoMetadata': <String, Object?>{
            'startOffset': '10s',
            'endOffset': '20s',
          },
        },
      );
    });

    test('on a file-data part, with one offset', () {
      expect(
        const FileData(
          'video/mp4',
          'gs://bucket/talk.mp4',
          videoMetadata: VideoMetadata(endOffset: Duration(minutes: 1)),
        ).toJson(),
        <String, Object?>{
          'fileData': <String, Object?>{
            'mimeType': 'video/mp4',
            'fileUri': 'gs://bucket/talk.mp4',
          },
          'videoMetadata': <String, Object?>{'endOffset': '60s'},
        },
      );
    });

    test('absent when null', () {
      expect(
        InlineDataPart(
          'video/mp4',
          bytes,
        ).toJson().containsKey('videoMetadata'),
        isFalse,
      );
      expect(
        const FileData(
          'video/mp4',
          'gs://b/v.mp4',
        ).toJson().containsKey('videoMetadata'),
        isFalse,
      );
    });

    test('read from a file-data part and written back', () {
      final Map<String, Object?> json = <String, Object?>{
        'fileData': <String, Object?>{
          'mimeType': 'video/mp4',
          'fileUri': 'gs://bucket/talk.mp4',
        },
        'videoMetadata': <String, Object?>{
          'startOffset': '1250s',
          'endOffset': '1570.500s',
        },
      };
      final FileData part = _part(json) as FileData;
      expect(part.videoMetadata?.startOffset, const Duration(seconds: 1250));
      expect(
        part.videoMetadata?.endOffset,
        const Duration(seconds: 1570, milliseconds: 500),
      );
      expect(part.toJson(), json);
    });

    test('read from an inline-data part', () {
      final InlineDataPart part =
          _part(<String, Object?>{
                'inlineData': <String, Object?>{
                  'mimeType': 'video/mp4',
                  'data': 'AAEC',
                },
                'videoMetadata': <String, Object?>{'startOffset': '0.5s'},
              })
              as InlineDataPart;
      expect(
        part.videoMetadata?.startOffset,
        const Duration(milliseconds: 500),
      );
      expect(part.videoMetadata?.endOffset, isNull);
    });

    test('durations: nanoseconds are cut to microseconds; a sign is kept', () {
      Duration? read(String text) =>
          (_part(<String, Object?>{
                    'fileData': <String, Object?>{
                      'mimeType': 'video/mp4',
                      'fileUri': 'gs://b/v.mp4',
                    },
                    'videoMetadata': <String, Object?>{'startOffset': text},
                  })
                  as FileData)
              .videoMetadata
              ?.startOffset;
      expect(read('1.123456789s'), const Duration(microseconds: 1123456));
      expect(read('-2s'), const Duration(seconds: -2));
      expect(read('3.1s'), const Duration(milliseconds: 3100));
    });

    for (final Object? wrong in <Object?>[
      '',
      's',
      '10',
      '10m',
      '1.s',
      '.5s',
      '1.1234567891s',
      '1e3s',
      ' 1s',
      '1s ',
      '+1s',
      '1234567890s',
      10,
      1.5,
      true,
      null,
      <String, Object?>{'seconds': 10},
    ]) {
      test('an offset of ${jsonEncode(wrong)} is null; the part stays', () {
        final Part part = _part(<String, Object?>{
          'fileData': <String, Object?>{
            'mimeType': 'video/mp4',
            'fileUri': 'gs://b/v.mp4',
          },
          'videoMetadata': <String, Object?>{
            'startOffset': wrong,
            'endOffset': '5s',
          },
        });
        expect(part, isA<FileData>());
        final VideoMetadata? metadata = (part as FileData).videoMetadata;
        expect(metadata?.startOffset, isNull);
        expect(metadata?.endOffset, const Duration(seconds: 5));
      });
    }

    for (final Object? wrong in <Object?>[null, '10s', 3, <Object?>[]]) {
      test('a ${wrong.runtimeType} videoMetadata is null', () {
        final Part part = _part(<String, Object?>{
          'fileData': <String, Object?>{
            'mimeType': 'video/mp4',
            'fileUri': 'gs://b/v.mp4',
          },
          'videoMetadata': wrong,
        });
        expect((part as FileData).videoMetadata, isNull);
      });
    }

    test('a part with only videoMetadata is still an UnknownPart', () {
      final Map<String, Object?> json = <String, Object?>{
        'videoMetadata': <String, Object?>{'startOffset': '1s'},
      };
      final Part part = _part(json);
      expect(part, isA<UnknownPart>());
      expect(part.toJson(), json);
    });

    test('a field this version does not model, such as fps, stays in raw', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        const <String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{
                    'fileData': <String, Object?>{
                      'mimeType': 'video/mp4',
                      'fileUri': 'gs://b/v.mp4',
                    },
                    'videoMetadata': <String, Object?>{
                      'startOffset': '1s',
                      'fps': 5,
                    },
                  },
                ],
              },
            },
          ],
        },
      );
      final FileData part =
          response.candidates.single.content.parts.single as FileData;
      expect(part.videoMetadata?.startOffset, const Duration(seconds: 1));
      expect(jsonEncode(response.raw), contains('"fps":5'));
    });

    test('sent on both backends, also by countTokens', () async {
      final AiTestEnv env = AiTestEnv(server: _server());
      final List<Content> prompt = <Content>[
        Content.multi(<Part>[
          const FileData(
            'video/mp4',
            'gs://bucket/talk.mp4',
            videoMetadata: VideoMetadata(
              startOffset: Duration(seconds: 1250),
              endOffset: Duration(seconds: 1570),
            ),
          ),
          InlineDataPart(
            'video/mp4',
            bytes,
            videoMetadata: const VideoMetadata(
              startOffset: Duration(milliseconds: 1500),
            ),
          ),
          const TextPart('Summarise this clip.'),
        ]),
      ];
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(model: _model);
        await model.generateContent(prompt);
        await model.generateContentStream(prompt).toList();
        await model.countTokens(prompt);
      }
      final List<Map<String, Object?>> bodies = _bodies(env);
      expect(bodies, hasLength(6));
      for (final Map<String, Object?> body in bodies) {
        final Map<String, Object?> content =
            (body['contents']! as List<Object?>).single!
                as Map<String, Object?>;
        expect(content['parts'], <Object?>[
          <String, Object?>{
            'fileData': <String, Object?>{
              'mimeType': 'video/mp4',
              'fileUri': 'gs://bucket/talk.mp4',
            },
            'videoMetadata': <String, Object?>{
              'startOffset': '1250s',
              'endOffset': '1570s',
            },
          },
          <String, Object?>{
            'inlineData': <String, Object?>{
              'mimeType': 'video/mp4',
              'data': 'AAEC',
            },
            'videoMetadata': <String, Object?>{'startOffset': '1.500s'},
          },
          <String, Object?>{'text': 'Summarise this clip.'},
        ]);
      }
    });
  });

  group('multi-speaker speech', () {
    const SpeechConfig twoSpeakers = SpeechConfig.multiSpeaker(
      languageCode: 'en-US',
      multiSpeakerVoiceConfig: MultiSpeakerVoiceConfig(
        speakerVoiceConfigs: <SpeakerVoiceConfig>[
          SpeakerVoiceConfig(speaker: 'Joe', voiceName: 'Kore'),
          SpeakerVoiceConfig(speaker: 'Jane', voiceName: 'Puck'),
        ],
      ),
    );

    const Map<String, Object?> twoSpeakersJson = <String, Object?>{
      'languageCode': 'en-US',
      'multiSpeakerVoiceConfig': <String, Object?>{
        'speakerVoiceConfigs': <Object?>[
          <String, Object?>{
            'speaker': 'Joe',
            'voiceConfig': <String, Object?>{
              'prebuiltVoiceConfig': <String, Object?>{'voiceName': 'Kore'},
            },
          },
          <String, Object?>{
            'speaker': 'Jane',
            'voiceConfig': <String, Object?>{
              'prebuiltVoiceConfig': <String, Object?>{'voiceName': 'Puck'},
            },
          },
        ],
      },
    };

    test('the speechConfig JSON', () {
      expect(twoSpeakers.toJson(), twoSpeakersJson);
      expect(twoSpeakers.voiceName, isNull);
    });

    test('the single-speaker JSON is unchanged', () {
      const SpeechConfig single = SpeechConfig(
        languageCode: 'en-US',
        voiceName: 'Kore',
      );
      expect(single.multiSpeakerVoiceConfig, isNull);
      expect(single.toJson(), <String, Object?>{
        'languageCode': 'en-US',
        'voiceConfig': <String, Object?>{
          'prebuiltVoiceConfig': <String, Object?>{'voiceName': 'Kore'},
        },
      });
    });

    test('sent on both backends, by generate, stream and count', () async {
      final AiTestEnv env = AiTestEnv(server: _server());
      final List<Content> prompt = <Content>[
        Content.multi(const <Part>[
          TextPart('Hi Jane.', speechMetadata: SpeechMetadata(speaker: 'Joe')),
          TextPart('Hi Joe!', speechMetadata: SpeechMetadata(speaker: 'Jane')),
        ]),
      ];
      for (final FirebaseAI ai in <FirebaseAI>[
        env.googleAI(),
        env.agentPlatform(),
      ]) {
        final GenerativeModel model = ai.generativeModel(
          model: _model,
          generationConfig: const GenerationConfig(
            responseModalities: <ResponseModality>[ResponseModality.audio],
            speechConfig: twoSpeakers,
          ),
        );
        await model.generateContent(prompt);
        await model.generateContentStream(prompt).toList();
        await model.countTokens(prompt);
      }
      final List<Map<String, Object?>> bodies = _bodies(env);
      expect(bodies, hasLength(6));
      for (final Map<String, Object?> body in bodies) {
        final Map<String, Object?> config =
            body['generationConfig']! as Map<String, Object?>;
        expect(config['speechConfig'], twoSpeakersJson);
        expect(config['responseModalities'], <Object?>['AUDIO']);
      }
    });

    SpeechConfig speakers(List<(String, String)> list) =>
        SpeechConfig.multiSpeaker(
          multiSpeakerVoiceConfig: MultiSpeakerVoiceConfig(
            speakerVoiceConfigs: <SpeakerVoiceConfig>[
              for (final (String speaker, String voice) in list)
                SpeakerVoiceConfig(speaker: speaker, voiceName: voice),
            ],
          ),
        );

    const String field =
        'generationConfig.speechConfig.multiSpeakerVoiceConfig.'
        'speakerVoiceConfigs';

    final Map<String, (SpeechConfig, String)> refused =
        <String, (SpeechConfig, String)>{
          'no speaker': (speakers(<(String, String)>[]), field),
          'one speaker': (speakers(<(String, String)>[('Joe', 'Kore')]), field),
          'three speakers': (
            speakers(<(String, String)>[
              ('Joe', 'Kore'),
              ('Jane', 'Puck'),
              ('Ann', 'Leda'),
            ]),
            field,
          ),
          'two speakers with one name': (
            speakers(<(String, String)>[('Joe', 'Kore'), ('Joe', 'Puck')]),
            '$field[1].speaker',
          ),
        };

    for (final MapEntry<String, (SpeechConfig, String)> entry
        in refused.entries) {
      test('${entry.key}: ArgumentError before any request', () async {
        final AiTestEnv env = AiTestEnv(server: _server());
        for (final FirebaseAI ai in <FirebaseAI>[
          env.googleAI(),
          env.agentPlatform(),
        ]) {
          final GenerativeModel model = ai.generativeModel(model: _model);
          final GenerationConfig config = GenerationConfig(
            speechConfig: entry.value.$1,
          );
          final Matcher refusal = throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => e.name,
              'name',
              entry.value.$2,
            ),
          );
          await expectLater(
            model.generateContent(<Content>[
              Content.text('hi'),
            ], generationConfig: config),
            refusal,
          );
          expect(
            () => model.generateContentStream(<Content>[
              Content.text('hi'),
            ], generationConfig: config),
            refusal,
          );
          await expectLater(
            ai
                .generativeModel(model: _model, generationConfig: config)
                .countTokens(<Content>[Content.text('hi')]),
            refusal,
          );
        }
        expect(env.server.requests, isEmpty);
      });
    }
  });
}
