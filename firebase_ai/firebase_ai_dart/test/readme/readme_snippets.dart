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

// README.md#set-up/1
Future<void> aiReadme_set_up_1() async {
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

// README.md#app-check-and-auth/1
Future<void> aiReadme_app_check_and_auth_1() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = ServerTokenProvider();
  }
}

// README.md#generate/1
Future<void> aiReadme_generate_1() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// README.md#generate/2
Future<void> aiReadme_generate_2() async {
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

// README.md#stream/1
Future<void> aiReadme_stream_1() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// README.md#chat/1
Future<void> aiReadme_chat_1() async {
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

// README.md#multimodal-input/1
Future<void> aiReadme_multimodal_input_1() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// README.md#function-calling/1
Future<void> aiReadme_function_calling_1() async {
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

// README.md#function-calling/2
Future<void> aiReadme_function_calling_2() async {
  final GenerativeModel autoTools = ai.generativeModel(
    model: '<a model name>',
    tools: <Tool>[
      Tool.functionDeclarations(<FunctionDeclaration>[
        AutoFunctionDeclaration(
          'current_weather',
          'The current weather in a city.',
          parameters: Schema.object(
            properties: <String, Schema>{
              'city': Schema.string(description: 'The name of the city.'),
            },
          ),
          callable: (Map<String, Object?> args) async {
            // Look the weather up for args['city'] here.
            return <String, Object?>{'sky': 'clear'};
          },
        ),
      ]),
    ],
  );
  final ChatSession autoChat = autoTools.startChat();
  final GenerateContentResponse weather = await autoChat.sendMessage(
    Content.text('What is the weather in Cluj-Napoca?'),
  );
  print(weather.text);
}

// README.md#server-prompt-templates/1
Future<void> aiReadme_server_prompt_templates_1() async {
  final TemplateGenerativeModel templates = ai.templateGenerativeModel();
  final GenerateContentResponse greeting = await templates.generateContent(
    'greeting-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  );
  print(greeting.text);
  await for (final GenerateContentResponse chunk in templates.generateContentStream(
    'greeting-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  )) {
    print(chunk.text ?? '');
  }
}

// README.md#server-prompt-templates/2
Future<void> aiReadme_server_prompt_templates_2() async {
  final TemplateGenerativeModel weatherTemplates = ai.templateGenerativeModel(
    tools: <TemplateTool>[
      TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
        TemplateAutoFunctionDeclaration(
          'fetchWeather',
          parameters: Schema.object(properties: <String, Schema>{'city': Schema.string()}),
          callable: (Map<String, Object?> args) async => <String, Object?>{'sky': 'clear'},
        ),
      ]),
    ],
  );
  final ChatSession weatherChat = weatherTemplates.startChat(
    'weather-chat-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  );
  final GenerateContentResponse answer = await weatherChat.sendMessage(Content.text('Weather in Cluj?'));
  print(answer.text);
}

// README.md#structured-output/1
Future<void> aiReadme_structured_output_1() async {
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

// README.md#safety-thinking-and-tools/1
Future<void> aiReadme_safety_thinking_and_tools_1() async {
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

// README.md#timeouts-and-cancel/1
Future<void> aiReadme_timeouts_and_cancel_1() async {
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

// ../../docs/guides/ai_logic.md#set-up/1
Future<void> aiGuide_set_up_1() async {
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

// ../../docs/guides/ai_logic.md#app-check-and-auth/1
Future<void> aiGuide_app_check_and_auth_1() async {
  void useProvider(FirebaseApp app) {
    app.appCheckProvider = GuideServerTokenProvider();
  }
}

// ../../docs/guides/ai_logic.md#generate/1
Future<void> aiGuide_generate_1() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Write a haiku about Dart.')],
  );
  print(response.text);
  print(response.usageMetadata?.totalTokenCount);
}

// ../../docs/guides/ai_logic.md#generate/2
Future<void> aiGuide_generate_2() async {
  final GenerativeModel concise = ai.generativeModel(
    model: '<a model name>',
    systemInstruction: Content.system('Answer in one short paragraph.'),
    generationConfig: const GenerationConfig(temperature: 0.4, maxOutputTokens: 400),
  );
}

// ../../docs/guides/ai_logic.md#generate/3
Future<void> aiGuide_generate_3() async {
  final GenerateContentResponse response = await model.generateContent(
    <Content>[Content.text('Summarize the plot of Hamlet.')],
  );
  final FinishReason? reason = response.candidates.firstOrNull?.finishReason;
  if (reason == FinishReason.maxTokens) {
    print('The answer was cut off, but it is usable: ${response.text}');
  }
}

// ../../docs/guides/ai_logic.md#count-tokens/1
Future<void> aiGuide_count_tokens_1() async {
  final CountTokensResponse count = await model.countTokens(
    <Content>[Content.text('How many tokens is this?')],
  );
  print(count.totalTokens);
}

// ../../docs/guides/ai_logic.md#stream/1
Future<void> aiGuide_stream_1() async {
  final Stream<GenerateContentResponse> chunks = model.generateContentStream(
    <Content>[Content.text('Tell me a short story.')],
  );
  await for (final GenerateContentResponse chunk in chunks) {
    print(chunk.text ?? '');
  }
}

// ../../docs/guides/ai_logic.md#chat/1
Future<void> aiGuide_chat_1() async {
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

// ../../docs/guides/ai_logic.md#chat/2
Future<void> aiGuide_chat_2() async {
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

// ../../docs/guides/ai_logic.md#multimodal-input/1
Future<void> aiGuide_multimodal_input_1() async {
  final Uint8List png = Uint8List.fromList(<int>[/* the bytes of an image */]);
  final GenerateContentResponse described = await model.generateContent(<Content>[
    Content.multi(<Part>[
      const TextPart('What is in this picture?'),
      InlineDataPart('image/png', png),
    ]),
  ]);
  print(described.text);
}

// ../../docs/guides/ai_logic.md#function-calling/1
Future<void> aiGuide_function_calling_1() async {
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

// ../../docs/guides/ai_logic.md#automatic-function-calling/1
Future<void> aiGuide_automatic_function_calling_1() async {
  final GenerativeModel autoTools = ai.generativeModel(
    model: '<a model name>',
    tools: <Tool>[
      Tool.functionDeclarations(<FunctionDeclaration>[
        AutoFunctionDeclaration(
          'current_weather',
          'The current weather in a city.',
          parameters: Schema.object(
            properties: <String, Schema>{
              'city': Schema.string(description: 'The name of the city.'),
            },
          ),
          callable: (Map<String, Object?> args) async {
            // Look the weather up for args['city'] here.
            return <String, Object?>{'sky': 'clear'};
          },
        ),
      ]),
    ],
  );
  final ChatSession autoChat = autoTools.startChat();
  final GenerateContentResponse weather = await autoChat.sendMessage(
    Content.text('What is the weather in Cluj-Napoca?'),
  );
  print(weather.text);
}

// ../../docs/guides/ai_logic.md#server-prompt-templates/1
Future<void> aiGuide_server_prompt_templates_1() async {
  final TemplateGenerativeModel templates = ai.templateGenerativeModel();
  final GenerateContentResponse greeting = await templates.generateContent(
    'greeting-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  );
  print(greeting.text);
  await for (final GenerateContentResponse chunk in templates.generateContentStream(
    'greeting-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  )) {
    print(chunk.text ?? '');
  }
}

// ../../docs/guides/ai_logic.md#template-chats-and-template-tools/1
Future<void> aiGuide_template_chats_and_template_tools_1() async {
  final TemplateGenerativeModel weatherTemplates = ai.templateGenerativeModel(
    tools: <TemplateTool>[
      TemplateTool.functionDeclarations(<TemplateFunctionDeclaration>[
        TemplateAutoFunctionDeclaration(
          'fetchWeather',
          parameters: Schema.object(properties: <String, Schema>{'city': Schema.string()}),
          callable: (Map<String, Object?> args) async => <String, Object?>{'sky': 'clear'},
        ),
        const TemplateFunctionDeclaration('bookTable'),
      ]),
    ],
  );
  final ChatSession weatherChat = weatherTemplates.startChat(
    'weather-chat-v1',
    inputs: <String, Object?>{'customerName': 'Ada'},
  );
  final GenerateContentResponse answer = await weatherChat.sendMessage(Content.text('Weather in Cluj?'));
  print(answer.text);
}

// ../../docs/guides/ai_logic.md#structured-output/1
Future<void> aiGuide_structured_output_1() async {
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

// ../../docs/guides/ai_logic.md#safety-thinking-and-tools/1
Future<void> aiGuide_safety_thinking_and_tools_1() async {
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

// ../../docs/guides/ai_logic.md#timeouts-and-cancel/1
Future<void> aiGuide_timeouts_and_cancel_1() async {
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

// ../../docs/guides/ai_logic.md#errors/1
Future<void> aiGuide_errors_1() async {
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
