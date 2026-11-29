// §5.4.1: every call returns the response; only `text` throws `response-error`, for a response
// with no candidate and a promptFeedback.blockReason, or for one of the 16 blocking finish reasons of the
// first candidate. MAX_TOKENS, OTHER, STOP and unknown never throw.
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const List<String> _blocking = <String>[
  'RECITATION',
  'SAFETY',
  'BLOCKLIST',
  'PROHIBITED_CONTENT',
  'SPII',
  'MALFORMED_FUNCTION_CALL',
  'IMAGE_SAFETY',
  'IMAGE_PROHIBITED_CONTENT',
  'IMAGE_OTHER',
  'NO_IMAGE',
  'IMAGE_RECITATION',
  'LANGUAGE',
  'UNEXPECTED_TOOL_CALL',
  'TOO_MANY_TOOL_CALLS',
  'MISSING_THOUGHT_SIGNATURE',
  'MALFORMED_RESPONSE',
];

const List<String> _nonBlocking = <String>[
  'STOP',
  'MAX_TOKENS',
  'OTHER',
  'FINISH_REASON_UNSPECIFIED',
  'A_REASON_FROM_THE_FUTURE',
];

const List<String> _blockReasons = <String>[
  'SAFETY',
  'OTHER',
  'BLOCKLIST',
  'PROHIBITED_CONTENT',
  'A_REASON_FROM_THE_FUTURE',
];

/// A first candidate with one part of each kind the accessors read.
Map<String, Object?> _candidate({
  Object? finishReason,
  String text = 'hello',
}) => <String, Object?>{
  'content': <String, Object?>{
    'role': 'model',
    'parts': <Object?>[
      <String, Object?>{'text': 'thinking', 'thought': true},
      <String, Object?>{'text': text},
      <String, Object?>{
        'inlineData': <String, Object?>{
          'mimeType': 'image/png',
          'data': 'AQID',
        },
      },
      <String, Object?>{
        'functionCall': <String, Object?>{
          'name': 'f',
          'args': <String, Object?>{},
        },
      },
    ],
  },
  'finishReason': ?finishReason,
};

GenerateContentResponse _response(
  List<Map<String, Object?>> candidates, {
  Object? promptFeedback,
}) => GenerateContentResponse.fromJson(<String, Object?>{
  'candidates': candidates,
  'promptFeedback': ?promptFeedback,
});

final Matcher _responseError = isA<FirebaseAIException>().having(
  (FirebaseAIException e) => e.code,
  'code',
  'response-error',
);

/// Each accessor, named, so a failure says which one.
final Map<String, Object? Function(GenerateContentResponse)> _accessors =
    <String, Object? Function(GenerateContentResponse)>{
      'text': (GenerateContentResponse r) => r.text,
      'thoughtSummary': (GenerateContentResponse r) => r.thoughtSummary,
      'inlineDataParts': (GenerateContentResponse r) => r.inlineDataParts,
      'functionCalls': (GenerateContentResponse r) => r.functionCalls,
    };

/// A blocked response: `text` throws `response-error`; the other accessors do not throw and give
/// nothing.
void expectBlocked(GenerateContentResponse response) {
  expect(() => response.text, throwsA(_responseError), reason: 'text');
  expect(response.thoughtSummary, isNull, reason: 'thoughtSummary');
  expect(response.inlineDataParts, isEmpty, reason: 'inlineDataParts');
  expect(response.functionCalls, isEmpty, reason: 'functionCalls');
}

void expectNoneThrows(GenerateContentResponse response) {
  _accessors.forEach((
    String name,
    Object? Function(GenerateContentResponse) read,
  ) {
    expect(() => read(response), returnsNormally, reason: name);
  });
}

int _appCounter = 0;

final class _Rig {
  _Rig(String body, {String contentType = 'application/json'}) {
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'test-api-key-marker',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'ai-finish-${_appCounter++}',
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

String _unaryBody(Object? finishReason) =>
    '{"candidates":[{"content":{"role":"model","parts":[{"text":"partial"}]},'
    '"finishReason":${finishReason == null ? 'null' : '"$finishReason"'}}]}';

String _blockedPromptBody(String reason) =>
    '{"promptFeedback":{"blockReason":"$reason","blockReasonMessage":"no"}}';

final List<Content> _prompt = <Content>[Content.text('hi')];

void main() {
  test('there are 16 blocking reasons', () {
    expect(_blocking.toSet(), hasLength(16));
  });

  group('a candidate that did not end badly', () {
    for (final String reason in _nonBlocking) {
      test('$reason: the four accessors return', () {
        final GenerateContentResponse response = _response(
          <Map<String, Object?>>[_candidate(finishReason: reason)],
        );
        expect(response.text, 'hello');
        expect(response.thoughtSummary, 'thinking');
        expect(response.inlineDataParts, hasLength(1));
        expect(response.inlineDataParts.single.mimeType, 'image/png');
        expect(response.functionCalls.single.name, 'f');
      });
    }

    test('no finish reason, and one that is not a string', () {
      expectNoneThrows(_response(<Map<String, Object?>>[_candidate()]));
      expectNoneThrows(
        _response(<Map<String, Object?>>[_candidate(finishReason: 5)]),
      );
    });

    test('an accessor is null or empty when no part matches', () {
      final GenerateContentResponse response = _response(<Map<String, Object?>>[
        <String, Object?>{
          'content': <String, Object?>{'parts': <Object?>[]},
          'finishReason': 'MAX_TOKENS',
        },
      ]);
      expect(response.text, isNull);
      expect(response.thoughtSummary, isNull);
      expect(response.inlineDataParts, isEmpty);
      expect(response.functionCalls, isEmpty);
    });
  });

  group(
    'the 16 blocking finish reasons make text throw and the other accessors give nothing',
    () {
      for (final String reason in _blocking) {
        test(reason, () {
          final GenerateContentResponse response = _response(
            <Map<String, Object?>>[_candidate(finishReason: reason)],
          );
          expectBlocked(response);
          try {
            response.text;
            fail('text did not throw');
          } on FirebaseAIException catch (error) {
            expect(error.response, same(response));
            expect(error.message, contains(reason));
          }
        });
      }
    },
  );

  group('no candidate', () {
    for (final String reason in _blockReasons) {
      test(
        'with the block reason $reason text throws and the others give nothing',
        () {
          final GenerateContentResponse response = _response(
            <Map<String, Object?>>[],
            promptFeedback: <String, Object?>{
              'blockReason': reason,
              'blockReasonMessage': 'no',
            },
          );
          expectBlocked(response);
          try {
            response.text;
            fail('text did not throw');
          } on FirebaseAIException catch (error) {
            expect(error.response, same(response));
          }
        },
      );
    }

    test('promptFeedback without blockReason does not throw', () {
      final List<Object> feedbacks = <Object>[
        <String, Object?>{},
        <String, Object?>{'blockReasonMessage': 'a message alone'},
        <String, Object?>{
          'safetyRatings': <Object?>[
            <String, Object?>{
              'category': 'HARM_CATEGORY_HARASSMENT',
              'probability': 'LOW',
            },
          ],
        },
        <String, Object?>{'blockReason': 5},
        <String, Object?>{'blockReason': null},
      ];
      for (final Object feedback in feedbacks) {
        final GenerateContentResponse response = _response(
          <Map<String, Object?>>[],
          promptFeedback: feedback,
        );
        expect(response.text, isNull, reason: '$feedback');
        expect(response.thoughtSummary, isNull);
        expect(response.inlineDataParts, isEmpty);
        expect(response.functionCalls, isEmpty);
      }
    });

    test('a promptFeedback that is not an object does not throw', () {
      expectNoneThrows(
        _response(<Map<String, Object?>>[], promptFeedback: 'blocked'),
      );
    });

    test('no candidate and no promptFeedback gives null and empty', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        const <String, Object?>{},
      );
      expect(response.text, isNull);
      expect(response.thoughtSummary, isNull);
      expect(response.inlineDataParts, isEmpty);
      expect(response.functionCalls, isEmpty);
    });

    test('usage alone is a chunk like any other', () {
      final GenerateContentResponse response = GenerateContentResponse.fromJson(
        const <String, Object?>{
          'usageMetadata': <String, Object?>{'totalTokenCount': 9},
        },
      );
      expectNoneThrows(response);
      expect(response.usageMetadata!.totalTokenCount, 9);
    });
  });

  group('only the first candidate counts', () {
    test('a blocking second candidate does not throw', () {
      final GenerateContentResponse response = _response(<Map<String, Object?>>[
        _candidate(finishReason: 'STOP', text: 'first'),
        _candidate(finishReason: 'SAFETY', text: 'second'),
      ]);
      expectNoneThrows(response);
      expect(response.text, 'first');
    });

    test('a blocking first candidate throws although the second is fine', () {
      expectBlocked(
        _response(<Map<String, Object?>>[
          _candidate(finishReason: 'SAFETY', text: 'first'),
          _candidate(finishReason: 'STOP', text: 'second'),
        ]),
      );
    });

    test('a block reason does not matter when there is a candidate', () {
      final GenerateContentResponse response = _response(
        <Map<String, Object?>>[_candidate(finishReason: 'STOP')],
        promptFeedback: <String, Object?>{'blockReason': 'SAFETY'},
      );
      expectNoneThrows(response);
      expect(response.text, 'hello');
    });
  });

  group('every call returns the response', () {
    for (final String reason in _blocking) {
      test(
        'generateContent returns a candidate that ended with $reason',
        () async {
          final _Rig rig = _Rig(_unaryBody(reason));
          addTearDown(rig.close);
          final GenerateContentResponse response = await rig.model
              .generateContent(_prompt);
          expect(response.candidates.single.finishReason, isNotNull);
          expect(() => response.text, throwsA(_responseError));
        },
      );
    }

    for (final String reason in <String>[
      'MAX_TOKENS',
      'OTHER',
      'STOP',
      'A_REASON_FROM_THE_FUTURE',
    ]) {
      test(
        'generateContent returns a candidate that ended with $reason',
        () async {
          final _Rig rig = _Rig(_unaryBody(reason));
          addTearDown(rig.close);
          final GenerateContentResponse response = await rig.model
              .generateContent(_prompt);
          expect(response.text, 'partial');
        },
      );
    }

    test('generateContent returns a blocked prompt', () async {
      final _Rig rig = _Rig(_blockedPromptBody('SAFETY'));
      addTearDown(rig.close);
      final GenerateContentResponse response = await rig.model.generateContent(
        _prompt,
      );
      expect(response.candidates, isEmpty);
      expect(response.promptFeedback!.blockReason, BlockReason.safety);
      expect(response.promptFeedback!.blockReasonMessage, 'no');
      expectBlocked(response);
    });

    test(
      'a stream emits chunks that ended badly, and a blocked prompt, and closes',
      () async {
        final _Rig rig = _Rig(
          'data: {"candidates":[{"content":{"parts":[{"text":"a"}]}}]}\n\n'
          'data: {"candidates":[{"content":{"parts":[{"text":"b"}]},"finishReason":"SAFETY"}]}\n\n'
          'data: {"promptFeedback":{"blockReason":"OTHER"}}\n\n'
          'data: {"usageMetadata":{"totalTokenCount":4}}\n\n',
          contentType: 'text/event-stream',
        );
        addTearDown(rig.close);
        final List<GenerateContentResponse> chunks = await rig.model
            .generateContentStream(_prompt)
            .toList();
        expect(chunks, hasLength(4));
        expect(chunks[0].text, 'a');
        expectBlocked(chunks[1]);
        expectBlocked(chunks[2]);
        expectNoneThrows(chunks[3]);
        expect(chunks[3].usageMetadata!.totalTokenCount, 4);
      },
    );

    test('a stream that ends with MAX_TOKENS is not an error', () async {
      final _Rig rig = _Rig(
        'data: {"candidates":[{"content":{"parts":[{"text":"a"}]},"finishReason":"MAX_TOKENS"}]}\n\n',
        contentType: 'text/event-stream',
      );
      addTearDown(rig.close);
      final List<GenerateContentResponse> chunks = await rig.model
          .generateContentStream(_prompt)
          .toList();
      expect(chunks.single.text, 'a');
      expect(
        chunks.single.candidates.single.finishReason,
        FinishReason.maxTokens,
      );
    });

    test('a chat send and a chat stream return a blocked reply', () async {
      final _Rig rig = _Rig(_unaryBody('SAFETY'));
      addTearDown(rig.close);
      final ChatSession chat = rig.model.startChat();
      final GenerateContentResponse sent = await chat.sendMessage(
        Content.text('hi'),
      );
      expect(sent.candidates.single.finishReason, FinishReason.safety);
      expect(() => sent.text, throwsA(_responseError));

      final _Rig streamRig = _Rig(
        'data: {"candidates":[{"content":{"parts":[{"text":"x"}]},"finishReason":"SAFETY"}]}\n\n',
        contentType: 'text/event-stream',
      );
      addTearDown(streamRig.close);
      final List<GenerateContentResponse> chunks = await streamRig.model
          .startChat()
          .sendMessageStream(Content.text('hi'))
          .toList();
      expect(chunks, hasLength(1));
      expect(() => chunks.single.text, throwsA(_responseError));
    });

    test('a chat send returns a blocked prompt', () async {
      final _Rig rig = _Rig(_blockedPromptBody('BLOCKLIST'));
      addTearDown(rig.close);
      final GenerateContentResponse response = await rig.model
          .startChat()
          .sendMessage(Content.text('hi'));
      expect(response.promptFeedback!.blockReason, BlockReason.blocklist);
      expectBlocked(response);
    });
  });
}
