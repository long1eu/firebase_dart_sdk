// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import
// ignore_for_file: unused_element

import 'dart:async';
import 'dart:typed_data';
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

late FirebaseApp app;
late FirebaseAI ai;
late GenerativeModel model;
late ChatSession chat;

class ServerTokenProvider extends AppCheckTokenProvider
    implements LimitedUseAppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    // Ask your own server for a session token here.
    return const AppCheckTokenResult('<a token from your server>');
  }

  @override
  Future<AppCheckTokenResult> getLimitedUseToken() async {
    // Ask your own server for a token that is good for one request.
    return const AppCheckTokenResult('<a limited-use token from your server>');
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

class GuideServerTokenProvider extends AppCheckTokenProvider
    implements LimitedUseAppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    // Ask your own server for a session token here.
    return const AppCheckTokenResult('<a token from your server>');
  }

  @override
  Future<AppCheckTokenResult> getLimitedUseToken() async {
    // Ask your own server for a token that is good for one request.
    return const AppCheckTokenResult('<a limited-use token from your server>');
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

// README.md:38
Future<void> aiReadmeLine38() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseAI ai = FirebaseAI.googleAI(app: app);
  final GenerativeModel model = ai.generativeModel(model: '<a model name>');
}

// README.md:83
Future<void> aiReadmeLine83() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = ServerTokenProvider();
  }
}

// README.md:126
Future<void> aiReadmeLine126() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// README.md:146
Future<void> aiReadmeLine146() async {
  final GenerativeModel concise = ai.generativeModel(
    model: '<a model name>',
    systemInstruction: Content.system('Answer in one short paragraph.'),
    generationConfig: const GenerationConfig(temperature: 0.4, maxOutputTokens: 400),
  );
  final CountTokensResponse count = await concise.countTokens(
    <Content>[Content.text('How many tokens is this?')],
  );
  print(count.totalTokens);
}

// README.md:163
Future<void> aiReadmeLine163() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// README.md:185
Future<void> aiReadmeLine185() async {
  final ChatSession chat = model.startChat();
  final GenerateContentResponse first = await chat.sendMessage(
    Content.text('My favourite number is 42.'),
  );
  print(first.text);
  await for (final GenerateContentResponse chunk in chat.sendMessageStream(
    Content.text('What is my favourite number?'),
  )) {
    print(chunk.text ?? '');
  }
  print(chat.history.length); // 4: two entries per successful turn
}

// README.md:224
Future<void> aiReadmeLine224() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// README.md:244
Future<void> aiReadmeLine244() async {
  final GenerativeModel withTools = ai.generativeModel(
    model: '<a model name>',
    tools: <Tool>[
      Tool.functionDeclarations(<FunctionDeclaration>[
        FunctionDeclaration(
          'current_weather',
          'The current weather in a city.',
          parameters: Schema.object(
            properties: <String, Schema>{
              'city': Schema.string(description: 'The name of the city.'),
            },
          ),
        ),
      ]),
    ],
  );
  final ChatSession toolChat = withTools.startChat();
  final GenerateContentResponse asked = await toolChat.sendMessage(
    Content.text('What is the weather in Cluj-Napoca?'),
  );
  if (asked.functionCalls.isNotEmpty) {
    final GenerateContentResponse answered = await toolChat.sendMessage(
      Content.functionResponses(<FunctionResponse>[
        for (final FunctionCall call in asked.functionCalls)
          FunctionResponse(call.name, <String, Object?>{'sky': 'clear'}, id: call.id),
      ]),
    );
    print(answered.text);
  }
}

// README.md:283
Future<void> aiReadmeLine283() async {
  final GenerativeModel json = ai.generativeModel(
    model: '<a model name>',
    generationConfig: GenerationConfig(
      responseMimeType: 'application/json',
      responseSchema: Schema.object(
        properties: <String, Schema>{
          'title': Schema.string(),
          'minutes': Schema.integer(),
        },
      ),
    ),
  );
}

// README.md:303
Future<void> aiReadmeLine303() async {
  final GenerativeModel careful = ai.generativeModel(
    model: '<a model name>',
    safetySettings: <SafetySetting>[
      SafetySetting(HarmCategory.dangerousContent, HarmBlockThreshold.low),
    ],
    generationConfig: const GenerationConfig(
      thinkingConfig: ThinkingConfig.withThinkingBudget(1024, includeThoughts: true),
    ),
    tools: <Tool>[Tool.googleSearch()],
  );
}

// README.md:331
Future<void> aiReadmeLine331() async {
  final Completer<void> stop = Completer<void>();
  final Future<GenerateContentResponse> pending = model.generateContent(
    <Content>[Content.text('Write a long essay.')],
    timeout: const Duration(seconds: 30),
    abortTrigger: stop.future,
  );
  // Later, for example from a button:
  stop.complete();
  try {
    await pending;
  } on FirebaseAIException catch (e) {
    print(e.code); // cancelled
  }
}

// ../../docs/guides/ai_logic.md:35
Future<void> aiGuideLine35() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '<the API key of the app>',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseAI ai = FirebaseAI.googleAI(app: app);
  final GenerativeModel model = ai.generativeModel(model: '<a model name>');
}

// ../../docs/guides/ai_logic.md:86
Future<void> aiGuideLine86() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = GuideServerTokenProvider();
  }
}

// ../../docs/guides/ai_logic.md:136
Future<void> aiGuideLine136() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// ../../docs/guides/ai_logic.md:154
Future<void> aiGuideLine154() async {
  final GenerativeModel concise = ai.generativeModel(
    model: '<a model name>',
    systemInstruction: Content.system('Answer in one short paragraph.'),
    generationConfig: const GenerationConfig(temperature: 0.4, maxOutputTokens: 400),
  );
}

// ../../docs/guides/ai_logic.md:174
Future<void> aiGuideLine174() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Summarize the plot of Hamlet.')],
  );
  final FinishReason? reason = response.candidates.firstOrNull?.finishReason;
  if (reason == FinishReason.maxTokens) {
    print('The answer was cut off, but it is usable: ${response.text}');
  }
}

// ../../docs/guides/ai_logic.md:194
Future<void> aiGuideLine194() async {
  final CountTokensResponse count = await model.countTokens(
    <Content>[Content.text('How many tokens is this?')],
  );
  print(count.totalTokens);
}

// ../../docs/guides/ai_logic.md:206
Future<void> aiGuideLine206() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// ../../docs/guides/ai_logic.md:233
Future<void> aiGuideLine233() async {
  final ChatSession chat = model.startChat();
  final GenerateContentResponse first = await chat.sendMessage(
    Content.text('My favourite number is 42.'),
  );
  print(first.text);
  await for (final GenerateContentResponse chunk in chat.sendMessageStream(
    Content.text('What is my favourite number?'),
  )) {
    print(chunk.text ?? '');
  }
  print(chat.history.length); // 4
}

// ../../docs/guides/ai_logic.md:282
Future<void> aiGuideLine282() async {
  final List<Content> turns = chat.history;
  if (turns.length > 6) {
    final int used = (await model.countTokens(turns)).totalTokens;
    if (used > 20000) {
      final ChatSession shorter = model.startChat(
        history: turns.sublist(turns.length - 6),
      );
      print(shorter.history.length);
    }
  }
}

// ../../docs/guides/ai_logic.md:297
Future<void> aiGuideLine297() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// ../../docs/guides/ai_logic.md:331
Future<void> aiGuideLine331() async {
  final GenerativeModel withTools = ai.generativeModel(
    model: '<a model name>',
    tools: <Tool>[
      Tool.functionDeclarations(<FunctionDeclaration>[
        FunctionDeclaration(
          'current_weather',
          'The current weather in a city.',
          parameters: Schema.object(
            properties: <String, Schema>{
              'city': Schema.string(description: 'The name of the city.'),
            },
          ),
        ),
      ]),
    ],
    toolConfig: const ToolConfig(
      functionCallingConfig: FunctionCallingConfig(mode: FunctionCallingMode.auto),
    ),
  );
  final ChatSession toolChat = withTools.startChat();
  GenerateContentResponse step = await toolChat.sendMessage(
    Content.text('What is the weather in Cluj-Napoca?'),
  );
  while (step.functionCalls.isNotEmpty) {
    final List<FunctionResponse> results = <FunctionResponse>[
      for (final FunctionCall call in step.functionCalls)
        FunctionResponse(call.name, <String, Object?>{'sky': 'clear'}, id: call.id),
    ];
    step = await toolChat.sendMessage(Content.functionResponses(results));
  }
  print(step.text);
}

// ../../docs/guides/ai_logic.md:373
Future<void> aiGuideLine373() async {
  final GenerativeModel json = ai.generativeModel(
    model: '<a model name>',
    generationConfig: GenerationConfig(
      responseMimeType: 'application/json',
      responseSchema: Schema.object(
        properties: <String, Schema>{
          'title': Schema.string(),
          'minutes': Schema.integer(),
          'vegetarian': Schema.boolean(),
        },
        optionalProperties: <String>['vegetarian'],
      ),
    ),
  );
  final GenerateContentResponse answer = await json.generateContent(
    <Content>[Content.text('Give me one quick dinner idea.')],
  );
  print(answer.text);
}

// ../../docs/guides/ai_logic.md:402
Future<void> aiGuideLine402() async {
  final GenerativeModel careful = ai.generativeModel(
    model: '<a model name>',
    safetySettings: <SafetySetting>[
      SafetySetting(HarmCategory.dangerousContent, HarmBlockThreshold.low),
    ],
    generationConfig: const GenerationConfig(
      thinkingConfig: ThinkingConfig.withThinkingBudget(1024, includeThoughts: true),
    ),
    tools: <Tool>[Tool.googleSearch()],
  );
}

// ../../docs/guides/ai_logic.md:432
Future<void> aiGuideLine432() async {
  final Completer<void> stop = Completer<void>();
  final Future<GenerateContentResponse> pending = model.generateContent(
    <Content>[Content.text('Write a long essay.')],
    timeout: const Duration(seconds: 30),
    abortTrigger: stop.future,
  );
  stop.complete();
  try {
    await pending;
  } on FirebaseAIException catch (e) {
    print('${e.code}, local: ${e.httpStatus == null}');
  }
}

// ../../docs/guides/ai_logic.md:475
Future<void> aiGuideLine475() async {
  try {
    await model.generateContent(<Content>[Content.text('Hello')]);
  } on FirebaseAIException catch (e) {
    print('${e.code}: ${e.message}');
    print('status ${e.httpStatus}, server ${e.serverStatus}, reason ${e.reason}');
    if (e.code == 'resource-exhausted') {
      print('retry after ${e.retryAfter}');
    }
  }
}
