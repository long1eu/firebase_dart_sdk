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

// README.md:65
Future<void> aiReadmeLine65() async {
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

// README.md:108
Future<void> aiReadmeLine108() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = ServerTokenProvider();
  }
}

// README.md:153
Future<void> aiReadmeLine153() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// README.md:173
Future<void> aiReadmeLine173() async {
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

// README.md:190
Future<void> aiReadmeLine190() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// README.md:210
Future<void> aiReadmeLine210() async {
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

// README.md:249
Future<void> aiReadmeLine249() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// README.md:269
Future<void> aiReadmeLine269() async {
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

// README.md:308
Future<void> aiReadmeLine308() async {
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

// README.md:328
Future<void> aiReadmeLine328() async {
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

// README.md:354
Future<void> aiReadmeLine354() async {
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

// ../../docs/guides/ai_logic.md:62
Future<void> aiGuideLine62() async {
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

// ../../docs/guides/ai_logic.md:109
Future<void> aiGuideLine109() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = GuideServerTokenProvider();
  }
}

// ../../docs/guides/ai_logic.md:161
Future<void> aiGuideLine161() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// ../../docs/guides/ai_logic.md:179
Future<void> aiGuideLine179() async {
  final GenerativeModel concise = ai.generativeModel(
    model: '<a model name>',
    systemInstruction: Content.system('Answer in one short paragraph.'),
    generationConfig: const GenerationConfig(temperature: 0.4, maxOutputTokens: 400),
  );
}

// ../../docs/guides/ai_logic.md:197
Future<void> aiGuideLine197() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Summarize the plot of Hamlet.')],
  );
  final FinishReason? reason = response.candidates.firstOrNull?.finishReason;
  if (reason == FinishReason.maxTokens) {
    print('The answer was cut off, but it is usable: ${response.text}');
  }
}

// ../../docs/guides/ai_logic.md:217
Future<void> aiGuideLine217() async {
  final CountTokensResponse count = await model.countTokens(
    <Content>[Content.text('How many tokens is this?')],
  );
  print(count.totalTokens);
}

// ../../docs/guides/ai_logic.md:229
Future<void> aiGuideLine229() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// ../../docs/guides/ai_logic.md:254
Future<void> aiGuideLine254() async {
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

// ../../docs/guides/ai_logic.md:303
Future<void> aiGuideLine303() async {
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

// ../../docs/guides/ai_logic.md:318
Future<void> aiGuideLine318() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// ../../docs/guides/ai_logic.md:345
Future<void> aiGuideLine345() async {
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

// ../../docs/guides/ai_logic.md:387
Future<void> aiGuideLine387() async {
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

// ../../docs/guides/ai_logic.md:416
Future<void> aiGuideLine416() async {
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

// ../../docs/guides/ai_logic.md:440
Future<void> aiGuideLine440() async {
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

// ../../docs/guides/ai_logic.md:482
Future<void> aiGuideLine482() async {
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
