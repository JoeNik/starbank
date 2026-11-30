import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import '../models/openai_config.dart';
import 'android_background_network_service.dart';
import '../utils/remote_json.dart';

/// OpenAI 服务
/// 封装对 OpenAI 兼容 API 的调用
class OpenAIService extends GetxService {
  late Box<OpenAIConfig> _configBox;
  int _backgroundRequestSeq = 0;

  // 当前配置
  final Rx<OpenAIConfig?> currentConfig = Rx<OpenAIConfig?>(null);

  // 所有配置列表
  final RxList<OpenAIConfig> configs = <OpenAIConfig>[].obs;

  Future<http.Response> _postWithBackgroundKeepAlive(
    Uri uri, {
    required Map<String, String> headers,
    required Object body,
    required Duration timeout,
    String text = '正在请求 AI 服务',
  }) {
    final operationId =
        'openai_${DateTime.now().microsecondsSinceEpoch}_${_backgroundRequestSeq++}';
    return AndroidBackgroundNetworkService.protect(
      operationId,
      () => http.post(uri, headers: headers, body: body).timeout(timeout),
      title: 'StarBank AI',
      text: text,
    );
  }

  Future<OpenAIService> init() async {
    // 注册适配器
    if (!Hive.isAdapterRegistered(10)) {
      Hive.registerAdapter(OpenAIConfigAdapter());
    }
    _configBox = await Hive.openBox<OpenAIConfig>('openai_configs');

    // 加载配置
    loadConfigs();

    return this;
  }

  void loadConfigs() {
    configs.assignAll(_configBox.values.toList());

    // 找到默认配置
    final defaultConfig = configs.firstWhereOrNull((c) => c.isDefault);
    if (defaultConfig != null) {
      currentConfig.value = defaultConfig;
    } else if (configs.isNotEmpty) {
      currentConfig.value = configs.first;
    }
  }

  /// 添加配置
  Future<void> addConfig(OpenAIConfig config) async {
    // 如果是第一个配置，设为默认
    if (configs.isEmpty) {
      config.isDefault = true;
    }

    await _configBox.put(config.id, config);
    loadConfigs();
  }

  /// 更新配置
  Future<void> updateConfig(OpenAIConfig config) async {
    await config.save();
    loadConfigs();
  }

  /// 删除配置
  Future<void> deleteConfig(OpenAIConfig config) async {
    await config.delete();
    loadConfigs();
  }

  /// 设置默认配置
  Future<void> setDefaultConfig(OpenAIConfig config) async {
    for (var c in configs) {
      c.isDefault = c.id == config.id;
      await c.save();
    }
    loadConfigs();
  }

  /// 测试连接并获取模型列表
  Future<List<String>> fetchModels(String baseUrl, String apiKey) async {
    try {
      final uri = buildOpenAiEndpointUri(baseUrl, '/v1/models');
      final operationId =
          'openai_models_${DateTime.now().microsecondsSinceEpoch}_${_backgroundRequestSeq++}';
      final response = await AndroidBackgroundNetworkService.protect(
        operationId,
        () => http.get(
          uri,
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
        ).timeout(const Duration(seconds: 10)),
        title: 'StarBank AI',
        text: '正在获取模型列表',
      );

      if (response.statusCode == 200) {
        final data = tryDecodeJsonObject(response.body);
        if (data == null) {
          throw Exception('获取模型失败: 响应为空或不是合法 JSON');
        }
        final list = asJsonList(data['data']);
        if (list == null) {
          throw Exception('获取模型失败: 响应缺少 data 数组');
        }
        final models = <String>[];
        for (final item in list) {
          final map = asJsonMap(item);
          final id = asNonEmptyString(map?['id']);
          if (id != null) models.add(id);
        }
        models.sort();
        return models;
      } else {
        throw Exception(openAiErrorMessage(response.body, response.statusCode));
      }
    } catch (e) {
      debugPrint('获取模型列表失败: $e');
      rethrow;
    }
  }

  /// 发送聊天请求
  Future<String> chat({
    required String systemPrompt,
    required String userMessage,
    OpenAIConfig? config,
    String? model,
  }) async {
    final cfg = config ?? currentConfig.value;
    if (cfg == null) {
      throw Exception('未配置 OpenAI');
    }

    // 完整的消息历史
    List<Map<String, dynamic>> messages = [
      {'role': 'system', 'content': systemPrompt},
      {'role': 'user', 'content': userMessage},
    ];

    try {
      final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/chat/completions');
      final headers = {
        'Authorization': 'Bearer ${cfg.apiKey}',
        'Content-Type': 'application/json',
      };

      // 构建请求体，显式指定 stream: false 以确保非流式响应
      Map<String, dynamic> requestBody = {
        'model': model ??
            (cfg.selectedModel.isNotEmpty
                ? cfg.selectedModel
                : 'gpt-3.5-turbo'),
        'messages': messages,
        'temperature': 0.7,
        'max_tokens': 2000,
        'stream': false,
      };

      // 如果启用联网搜索，添加工具定义
      if (cfg.enableWebSearch) {
        requestBody['tools'] = [
          {
            'type': 'function',
            'function': {
              'name': 'web_search',
              'description': 'Search the internet for real-time information',
              'parameters': {
                'type': 'object',
                'properties': {
                  'query': {
                    'type': 'string',
                    'description': 'The search query',
                  },
                },
                'required': ['query'],
              },
            },
          }
        ];
      }

      var response = await _postWithBackgroundKeepAlive(
        uri,
        headers: headers,
        body: jsonEncode(requestBody),
        timeout: const Duration(seconds: 180),
      );

      if (response.statusCode != 200) {
        throw Exception(
            openAiErrorMessage(response.body, response.statusCode));
      }

      var data = _parseResponseBody(utf8.decode(response.bodyBytes));
      var message = _requireChatMessage(data);

      // 检查是否有工具调用
      if (message['tool_calls'] != null) {
        final toolCalls = asJsonList(message['tool_calls']) ?? const [];
        messages.add(message); // 添加助手的回复（包含工具调用）

        for (var toolCall in toolCalls) {
          final toolMap = asJsonMap(toolCall);
          final functionMap = asJsonMap(toolMap?['function']);
          if (functionMap != null && functionMap['name'] == 'web_search') {
            final args = tryDecodeJsonObject(
                  asNonEmptyString(functionMap['arguments']) ?? '') ??
                <String, dynamic>{};
            final query = args['query'];

            // 模拟搜索结果
            final searchResult = "Simulated search result for: '$query'. \n"
                "Note: Actual web search is not available without a backend proxy or Search API Key. "
                "Please answer based on this context.";

            messages.add({
              'role': 'tool',
              'tool_call_id': toolMap?['id'],
              'name': 'web_search',
              'content': searchResult,
            });
          }
        }

        // 再次调用模型
        requestBody['messages'] = messages;
        requestBody.remove('tools'); // 必须移除 tools 这里的简单实现防止多轮

        response = await _postWithBackgroundKeepAlive(
          uri,
          headers: headers,
          body: jsonEncode(requestBody),
          timeout: const Duration(seconds: 180),
        );

        if (response.statusCode != 200) {
          throw Exception('Tool response failed');
        }

        data = _parseResponseBody(utf8.decode(response.bodyBytes));
        message = _requireChatMessage(data);
      }

      return _requireMessageContent(message);
    } catch (e) {
      debugPrint('OpenAI 请求失败: $e');
      rethrow;
    }
  }

  /// 发送带历史上下文的聊天请求（多轮对话）
  /// [messages] 完整的消息列表，格式为 OpenAI messages 数组
  ///   例：[{role: system, content: ...}, {role: user, content: ...}, {role: assistant, content: ...}, ...]
  /// [config] 可选，不传则使用 currentConfig
  /// [model] 可选，不传则使用 config 中的 selectedModel
  /// [enableWebSearch] 可选，是否启用联网搜索，不传则使用 config 中的 enableWebSearch
  Future<String> chatWithHistory({
    required List<Map<String, dynamic>> messages,
    OpenAIConfig? config,
    String? model,
    bool? enableWebSearch,
  }) async {
    final cfg = config ?? currentConfig.value;
    if (cfg == null) {
      throw Exception('未配置 OpenAI');
    }

    // 直接使用传入的 messages，便于支持多轮对话上下文
    final List<Map<String, dynamic>> chatMessages = List.of(messages);

    // 联网搜索开关：参数优先级高于配置
    final bool webSearchEnabled = enableWebSearch ?? cfg.enableWebSearch;

    try {
      final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/chat/completions');
      final headers = {
        'Authorization': 'Bearer ${cfg.apiKey}',
        'Content-Type': 'application/json',
      };

      // 构建请求体，显式指定 stream: false 以确保非流式响应
      Map<String, dynamic> requestBody = {
        'model': model ??
            (cfg.selectedModel.isNotEmpty
                ? cfg.selectedModel
                : 'gpt-3.5-turbo'),
        'messages': chatMessages,
        'temperature': 0.7,
        'max_tokens': 2000,
        'stream': false,
      };

      // 如果启用联网搜索，添加工具定义
      if (webSearchEnabled) {
        requestBody['tools'] = [
          {
            'type': 'function',
            'function': {
              'name': 'web_search',
              'description': 'Search the internet for real-time information',
              'parameters': {
                'type': 'object',
                'properties': {
                  'query': {
                    'type': 'string',
                    'description': 'The search query',
                  },
                },
                'required': ['query'],
              },
            },
          }
        ];
      }

      var response = await _postWithBackgroundKeepAlive(
        uri,
        headers: headers,
        body: jsonEncode(requestBody),
        timeout: const Duration(seconds: 180),
      );

      if (response.statusCode != 200) {
        throw Exception(
            openAiErrorMessage(response.body, response.statusCode));
      }

      var data = _parseResponseBody(utf8.decode(response.bodyBytes));
      var message = _requireChatMessage(data);

      // 检查是否有工具调用
      if (message['tool_calls'] != null) {
        final toolCalls = asJsonList(message['tool_calls']) ?? const [];
        chatMessages.add(message); // 添加助手的回复（包含工具调用）

        for (var toolCall in toolCalls) {
          final toolMap = asJsonMap(toolCall);
          final functionMap = asJsonMap(toolMap?['function']);
          if (functionMap != null && functionMap['name'] == 'web_search') {
            final args = tryDecodeJsonObject(
                  asNonEmptyString(functionMap['arguments']) ?? '') ??
                <String, dynamic>{};
            final query = args['query'];

            // 模拟搜索结果
            final searchResult = "Simulated search result for: '$query'. \n"
                "Note: Actual web search is not available without a backend proxy or Search API Key. "
                "Please answer based on this context.";

            chatMessages.add({
              'role': 'tool',
              'tool_call_id': toolMap?['id'],
              'name': 'web_search',
              'content': searchResult,
            });
          }
        }

        // 再次调用模型
        requestBody['messages'] = chatMessages;
        requestBody.remove('tools'); // 必须移除 tools 这里的简单实现防止多轮

        response = await _postWithBackgroundKeepAlive(
          uri,
          headers: headers,
          body: jsonEncode(requestBody),
          timeout: const Duration(seconds: 180),
        );

        if (response.statusCode != 200) {
          throw Exception('Tool response failed');
        }

        data = _parseResponseBody(utf8.decode(response.bodyBytes));
        message = _requireChatMessage(data);
      }

      return _requireMessageContent(message);
    } catch (e) {
      debugPrint('OpenAI 请求失败: $e');
      rethrow;
    }
  }

  /// 发送带图片的聊天请求，用于 OCR / 视觉理解。
  Future<String> chatWithImage({
    required String systemPrompt,
    required String userMessage,
    required String imageBase64,
    String mimeType = 'image/jpeg',
    OpenAIConfig? config,
    String? model,
    int maxTokens = 1500,
  }) async {
    final cfg = config ?? currentConfig.value;
    if (cfg == null) {
      throw Exception('未配置 OpenAI');
    }

    try {
      final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/chat/completions');
      final requestBody = {
        'model': model ??
            (cfg.selectedModel.isNotEmpty ? cfg.selectedModel : 'gpt-4o-mini'),
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': userMessage},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:$mimeType;base64,$imageBase64',
                },
              },
            ],
          },
        ],
        'temperature': 0.1,
        'max_tokens': maxTokens,
        'stream': false,
      };

      final response = await _postWithBackgroundKeepAlive(
        uri,
        headers: {
          'Authorization': 'Bearer ${cfg.apiKey}',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(requestBody),
        timeout: const Duration(seconds: 180),
        text: '正在进行图片识别',
      );

      if (response.statusCode != 200) {
        final errorText = utf8.decode(response.bodyBytes);
        String message = '请求失败: ${response.statusCode}';
        try {
          final error = jsonDecode(errorText);
          message = error['error']?['message'] ?? error['message'] ?? message;
        } catch (_) {
          message = '$message $errorText';
        }
        throw Exception(
          '$message\n当前模型可能不支持图片识别，请切换到支持视觉的模型后重试。',
        );
      }

      final data = _parseResponseBody(utf8.decode(response.bodyBytes));
      return _requireChatContent(data);
    } catch (e) {
      debugPrint('OpenAI 图片识别请求失败: $e');
      rethrow;
    }
  }

  /// 导出配置(用于备份)
  List<Map<String, dynamic>> exportConfigs() {
    return configs.map((c) => c.toJson()).toList();
  }

  /// 导入配置(用于恢复)
  Future<void> importConfigs(List<dynamic> data) async {
    for (var item in data) {
      final config = OpenAIConfig.fromJson(item as Map<String, dynamic>);
      await _configBox.put(config.id, config);
    }
    loadConfigs();
  }

  /// 生成新年故事
  /// [count] 生成数量(1-3)
  /// [theme] 故事主题
  /// [customPrompt] 自定义提示词(可选)
  Future<List<Map<String, dynamic>>> generateStories({
    required int count,
    String? theme,
    String? customPrompt,
    OpenAIConfig? config,
    String? model,
  }) async {
    if (count < 1 || count > 3) {
      throw Exception('生成数量必须在 1-3 之间');
    }

    final systemPrompt = '''你是一个专业的儿童故事创作者,擅长创作适合儿童的中国新年相关故事。
请严格按照 JSON 格式返回,不要添加任何其他文字说明。''';

    final userPrompt = customPrompt ??
        '''请生成 $count 个关于中国传统春节习俗及其由来的科普故事，适合儿童阅读。

重点：不要生成虚构的童话故事，而是要以生动有趣的方式讲解真实的民俗知识（如：为什么过年要吃饺子？春联的由来？压岁钱的寓意？）。

要求:
1. ${theme != null ? '故事主题: $theme' : '主题必须围绕春节传统习俗的由来、传说或具体礼仪（例如：年兽的传说、贴福字的由来、拜年的礼仪、元宵节的习俗等）'}
2. 每个故事包含 5-7 个页面
3. 每页包含: text(展示文本，简练有趣)、emoji(相关表情)、tts(口语化播报，语气亲切，适合讲给孩子听)
4. 至少包含 1 个互动问题，考察孩子对刚才科普知识的理解，问题包含: text(问题)、options(3个选项数组)、correctIndex(正确答案索引0-2)
5. 内容必须准确、有教育意义，弘扬传统文化
6. 时长控制在 1-2 分钟

返回格式(JSON数组):
[
  {
    "id": "唯一标识(使用拼音_时间戳)",
    "title": "故事标题",
    "emoji": "🎊",
    "duration": "2分钟",
    "pages": [
      {
        "text": "故事文本",
        "emoji": "😊",
        "tts": "语音播报文本",
        "question": {
          "text": "问题文本",
          "options": ["选项1", "选项2", "选项3"],
          "correctIndex": 0
        }
      }
    ]
  }
]

请直接返回 JSON 数组,不要添加任何解释文字。''';

    try {
      final response = await chat(
        systemPrompt: systemPrompt,
        userMessage: userPrompt,
        config: config,
        model: model,
      );

      // 提取 JSON 内容(处理可能的 markdown 代码块)
      String jsonStr = response.trim();
      if (jsonStr.startsWith('```json')) {
        jsonStr = jsonStr.substring(7);
      } else if (jsonStr.startsWith('```')) {
        jsonStr = jsonStr.substring(3);
      }
      if (jsonStr.endsWith('```')) {
        jsonStr = jsonStr.substring(0, jsonStr.length - 3);
      }
      jsonStr = jsonStr.trim();

      final stories = tryDecodeJsonList(jsonStr);
      if (stories == null) {
        throw Exception('生成故事失败: AI 返回为空或不是 JSON 数组');
      }
      return stories
          .map(asJsonMap)
          .whereType<Map<String, dynamic>>()
          .toList();
    } catch (e) {
      debugPrint('生成故事失败: $e');
      rethrow;
    }
  }

  /// 生成新年问答题目
  /// [count] 生成数量(1-3)
  /// [category] 题目分类
  /// [customPrompt] 自定义提示词(可选)
  Future<List<Map<String, dynamic>>> generateQuizQuestions({
    required int count,
    String? category,
    String? customPrompt,
    OpenAIConfig? config,
    String? model,
  }) async {
    if (count < 1 || count > 3) {
      throw Exception('生成数量必须在 1-3 之间');
    }

    final systemPrompt = '''你是一个专业的儿童教育专家,擅长设计适合儿童的中国新年知识问答题。
请严格按照 JSON 格式返回,不要添加任何其他文字说明。''';

    final userPrompt = customPrompt ??
        '''请生成 $count 道关于中国新年的问答题。

要求:
1. ${category != null ? '题目分类: $category' : '分类可以是习俗、美食、传说、文化等'}
2. 每题包含: 问题、emoji、4个选项、正确答案索引(0-3)、知识点解释
3. 难度适合 3-8 岁儿童
4. 知识点解释要简单易懂,有教育意义
5. 选项要有一定迷惑性
6. 正确答案的位置必须随机分布(不要总是选项1)，不要固定在某个位置

返回格式(JSON数组):
[
  {
    "id": "唯一标识(使用拼音_时间戳)",
    "question": "问题文本",
    "emoji": "🎊",
    "options": ["选项1", "选项2", "选项3", "选项4"],
    "correctIndex": 0,
    "explanation": "知识点解释",
    "category": "${category ?? 'general'}"
  }
]

请直接返回 JSON 数组,不要添加任何解释文字。''';

    try {
      final response = await chat(
        systemPrompt: systemPrompt,
        userMessage: userPrompt,
        config: config,
        model: model,
      );

      // 提取 JSON 内容(处理可能的 markdown 代码块)
      String jsonStr = response.trim();
      if (jsonStr.startsWith('```json')) {
        jsonStr = jsonStr.substring(7);
      } else if (jsonStr.startsWith('```')) {
        jsonStr = jsonStr.substring(3);
      }
      if (jsonStr.endsWith('```')) {
        jsonStr = jsonStr.substring(0, jsonStr.length - 3);
      }
      jsonStr = jsonStr.trim();

      final questions = tryDecodeJsonList(jsonStr);
      if (questions == null) {
        throw Exception('生成题目失败: AI 返回为空或不是 JSON 数组');
      }
      return questions
          .map(asJsonMap)
          .whereType<Map<String, dynamic>>()
          .toList();
    } catch (e) {
      debugPrint('生成题目失败: $e');
      rethrow;
    }
  }

  /// 验证生成的故事格式是否正确
  bool validateStoryFormat(Map<String, dynamic> story) {
    try {
      if (!story.containsKey('id') ||
          !story.containsKey('title') ||
          !story.containsKey('emoji') ||
          !story.containsKey('duration') ||
          !story.containsKey('pages')) {
        return false;
      }

      final pages = story['pages'] as List;
      if (pages.isEmpty) return false;

      for (var page in pages) {
        if (!page.containsKey('text') ||
            !page.containsKey('emoji') ||
            !page.containsKey('tts')) {
          return false;
        }
      }

      return true;
    } catch (e) {
      return false;
    }
  }

  /// 验证生成的题目格式是否正确
  bool validateQuestionFormat(Map<String, dynamic> question) {
    try {
      if (!question.containsKey('id') ||
          !question.containsKey('question') ||
          !question.containsKey('emoji') ||
          !question.containsKey('options') ||
          !question.containsKey('correctIndex') ||
          !question.containsKey('explanation') ||
          !question.containsKey('category')) {
        return false;
      }

      final options = question['options'] as List;
      if (options.length != 4) return false;

      final correctIndex = question['correctIndex'] as int;
      if (correctIndex < 0 || correctIndex >= 4) return false;

      return true;
    } catch (e) {
      return false;
    }
  }

  /// 判断模型名是否为常见生图模型
  static bool isImageModelName(String modelName) {
    final lower = modelName.toLowerCase();
    return lower.contains('gpt-image') ||
        lower.contains('image-2.') ||
        lower.contains('image2.') ||
        lower.contains('dall-e') ||
        lower.contains('imagen') ||
        lower.contains('grok-imagine') ||
        lower.contains('flux') ||
        lower.contains('stable-diffusion') ||
        lower.contains('nano-banana') ||
        lower.contains('seedream') ||
        lower.contains('jimeng') ||
        lower.contains('midjourney') ||
        lower.endsWith('-image') ||
        lower.contains('-image-');
  }

  /// 从可用模型列表中挑选推荐的生图模型
  static String? pickRecommendedImageModel(List<String> models) {
    if (models.isEmpty) return null;
    const priorityPatterns = [
      'gpt-image-2.6',
      'gpt-image-2.5',
      'gpt-image',
      'dall-e-3',
      'dall-e',
    ];
    for (final pattern in priorityPatterns) {
      final hit = models.firstWhereOrNull(
        (m) => m.toLowerCase().contains(pattern),
      );
      if (hit != null) return hit;
    }
    return models.firstWhereOrNull(isImageModelName) ?? models.first;
  }

  /// 是否优先使用流式 Chat 接口生图（如 grok-imagine / flux / stable-diffusion）
  bool _shouldPreferStreamChatImageApi(String modelName) {
    final lower = modelName.toLowerCase();
    return lower.contains('grok-imagine') ||
        lower.contains('flux') ||
        lower.contains('stable-diffusion');
  }

  /// 是否优先使用非流式 Chat 多模态接口生图（如 gemini-*-image / nano-banana）
  bool _shouldPreferChatImageApi(String modelName) {
    final lower = modelName.toLowerCase();
    return (lower.contains('gemini') && !lower.contains('imagen')) ||
        lower.contains('nano-banana');
  }

  /// 是否应尝试跨端点回退（避免对鉴权失败/限流等明确错误做无意义重试）
  bool _shouldFallbackImageEndpoint(Object error) {
    if (error is _ImageApiHttpException) {
      const noRetryStatuses = {401, 403, 429};
      return !noRetryStatuses.contains(error.statusCode);
    }
    return error is FormatException ||
        error.toString().contains('未能从响应中提取到图片');
  }

  /// 生成图片(多张)
  ///
  /// 兼容标准 OpenAI `/v1/images/generations`（含 `dall-e-*`、`gpt-image-1/2/2.5/2.6`）、
  /// `/v1/chat/completions` 多模态或 Markdown 图片返回、以及 SSE 流式生图接口，
  /// 并在主端点不匹配时自动进行安全的端点回退。
  Future<List<String>> generateImages({
    required String prompt,
    int n = 1,
    OpenAIConfig? config,
    String? model,
  }) async {
    final cfg = config ?? currentConfig.value;
    if (cfg == null) {
      throw Exception('未配置 OpenAI');
    }

    final targetCount = n < 1 ? 1 : n;
    final modelName = (model != null && model.trim().isNotEmpty)
        ? model.trim()
        : (cfg.selectedModel.trim().isNotEmpty
            ? cfg.selectedModel.trim()
            : 'dall-e-3');

    if (_shouldPreferStreamChatImageApi(modelName)) {
      debugPrint('🔄 检测到流式图片生成模型 ($modelName)，优先使用流式 Chat 接口');
      try {
        return await generateImagesStream(
          prompt: prompt,
          n: targetCount,
          config: cfg,
          model: modelName,
        );
      } catch (e) {
        if (!_shouldFallbackImageEndpoint(e)) rethrow;
        debugPrint('⚠️ 流式 Chat 生图失败，回退至标准 Images 接口: $e');
        return _generateImagesViaImagesEndpoint(
          prompt,
          targetCount,
          cfg,
          modelName,
        );
      }
    }

    if (_shouldPreferChatImageApi(modelName)) {
      debugPrint('💬 检测到多模态 Chat 生图模型 ($modelName)，优先使用 Chat 接口');
      try {
        return await _generateImagesViaChatEndpoint(
          prompt,
          targetCount,
          cfg,
          modelName,
        );
      } catch (e) {
        if (!_shouldFallbackImageEndpoint(e)) rethrow;
        debugPrint('⚠️ Chat 接口生图失败，回退至标准 Images 接口: $e');
        return _generateImagesViaImagesEndpoint(
          prompt,
          targetCount,
          cfg,
          modelName,
        );
      }
    }

    // 标准生图模型（含 gpt-image-2.5 / gpt-image-2.6 / dall-e 等）：
    // 优先请求标准 /v1/images/generations，不兼容时回退到 /v1/chat/completions
    try {
      return await _generateImagesViaImagesEndpoint(
        prompt,
        targetCount,
        cfg,
        modelName,
      );
    } catch (e) {
      if (!_shouldFallbackImageEndpoint(e)) rethrow;
      debugPrint('⚠️ 标准 Images 接口失败，尝试兼容 Chat 接口 ($modelName): $e');
      try {
        return await _generateImagesViaChatEndpoint(
          prompt,
          targetCount,
          cfg,
          modelName,
        );
      } catch (chatErr) {
        if (!_shouldFallbackImageEndpoint(chatErr)) rethrow;
        debugPrint('⚠️ 非流式 Chat 生图失败，尝试流式 Chat 接口 ($modelName): $chatErr');
        return generateImagesStream(
          prompt: prompt,
          n: targetCount,
          config: cfg,
          model: modelName,
        );
      }
    }
  }

  /// 调用标准 `/v1/images/generations` 接口生图（兼容 dall-e、gpt-image-2.5/2.6 等）
  Future<List<String>> _generateImagesViaImagesEndpoint(
    String prompt,
    int n,
    OpenAIConfig cfg,
    String modelName,
  ) async {
    final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/images/generations');
    final isDallE3 = modelName.toLowerCase().contains('dall-e-3');

    debugPrint('🎨 ========== 标准生图请求 (images/generations) ==========');
    debugPrint('📍 API 地址: $uri');
    debugPrint('🤖 模型: $modelName | 数量: $n');

    Future<List<String>> requestBatch(int batchN) async {
      final requestBody = <String, dynamic>{
        'model': modelName,
        'prompt': prompt,
        'n': batchN,
      };

      final response = await _postWithBackgroundKeepAlive(
        uri,
        headers: {
          'Authorization': 'Bearer ${cfg.apiKey}',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(requestBody),
        timeout: const Duration(seconds: 300),
        text: '正在生成图片',
      );

      debugPrint('📥 响应状态码: ${response.statusCode}, 字节数: ${response.bodyBytes.length}');

      if (response.statusCode != 200) {
        final errorBody = utf8.decode(response.bodyBytes, allowMalformed: true);
        final errorMsg = openAiErrorMessage(errorBody, response.statusCode);
        debugPrint('❌ 标准生图错误响应: $errorMsg');
        throw _ImageApiHttpException(response.statusCode, errorMsg);
      }

      final responseText = utf8.decode(response.bodyBytes);
      final data = _parseResponseBody(responseText);
      final urls = extractGeneratedImageUrls(data);
      if (urls.isEmpty) {
        throw const FormatException('图片响应中未找到有效图片数据');
      }
      return urls;
    }

    // DALL-E 3 明确不支持 n > 1，直接逐张请求
    if (isDallE3 && n > 1) {
      debugPrint('⚠️ DALL-E 3 不支持 n>1，将循环生成 $n 张图片');
      final allUrls = <String>[];
      for (int i = 0; i < n; i++) {
        allUrls.addAll(await requestBatch(1));
        if (i < n - 1) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
      return allUrls;
    }

    if (n == 1) {
      return requestBatch(1);
    }

    // 多张请求：优先尝试单次 n=n；若上游只支持 n=1（报错 400/422 或返回数量不足），补齐至 n 张
    try {
      final results = <String>[];
      final initial = await requestBatch(n);
      results.addAll(initial);
      while (results.length < n) {
        await Future.delayed(const Duration(milliseconds: 500));
        final extra = await requestBatch(1);
        results.addAll(extra);
      }
      return results.take(n).toList();
    } on _ImageApiHttpException catch (e) {
      if (e.statusCode == 400 || e.statusCode == 422) {
        debugPrint('⚠️ 上游对 n=$n 返回 ${e.statusCode}，降级为逐张循环生成');
        final allUrls = <String>[];
        for (int i = 0; i < n; i++) {
          allUrls.addAll(await requestBatch(1));
          if (i < n - 1) {
            await Future.delayed(const Duration(milliseconds: 500));
          }
        }
        return allUrls;
      }
      rethrow;
    }
  }

  /// 调用 `/v1/chat/completions` 接口生图（兼容非流式与中转多模态格式）
  Future<List<String>> _generateImagesViaChatEndpoint(
    String prompt,
    int n,
    OpenAIConfig cfg,
    String modelName,
  ) async {
    final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/chat/completions');
    debugPrint('🎨 ========== Chat 生图请求 (chat/completions) ==========');
    debugPrint('📍 API 地址: $uri');
    debugPrint('🤖 模型: $modelName | 数量: $n');

    Future<List<String>> requestSingle() async {
      final requestBody = {
        'model': modelName,
        'messages': [
          {
            'role': 'user',
            'content': '生成图片：$prompt',
          }
        ],
        'stream': false,
      };

      final response = await _postWithBackgroundKeepAlive(
        uri,
        headers: {
          'Authorization': 'Bearer ${cfg.apiKey}',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(requestBody),
        timeout: const Duration(seconds: 300),
        text: '正在生成图片',
      );

      debugPrint('📥 响应状态码: ${response.statusCode}, 字节数: ${response.bodyBytes.length}');

      if (response.statusCode != 200) {
        final errorBody = utf8.decode(response.bodyBytes, allowMalformed: true);
        final errorMsg = openAiErrorMessage(errorBody, response.statusCode);
        debugPrint('❌ Chat 生图错误响应: $errorMsg');
        throw _ImageApiHttpException(response.statusCode, errorMsg);
      }

      final responseText = utf8.decode(response.bodyBytes);
      final data = _parseResponseBody(responseText);
      final urls = extractGeneratedImageUrls(data);
      if (urls.isEmpty) {
        throw const FormatException('未能从 Chat 响应中提取到图片');
      }
      return urls;
    }

    final results = <String>[];
    final seen = <String>{};
    for (int i = 0; i < n; i++) {
      final batch = await requestSingle();
      for (final u in batch) {
        if (seen.add(u)) {
          results.add(u);
        }
      }
      if (results.length >= n) break;
      if (i < n - 1) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }
    return results;
  }

  /// 生成单张图片 (兼容旧代码)
  Future<String> generateImage({
    required String prompt,
    OpenAIConfig? config,
    String? model,
  }) async {
    final images = await generateImages(
      prompt: prompt,
      n: 1,
      config: config,
      model: model,
    );
    return images.first;
  }

  /// 使用流式API生成图片 (支持 grok-imagine / flux / 兼容 SSE 多模态格式)
  /// 返回图片URL列表或base64数据URI列表
  Future<List<String>> generateImagesStream({
    required String prompt,
    int n = 1,
    OpenAIConfig? config,
    String? model,
  }) async {
    final cfg = config ?? currentConfig.value;
    if (cfg == null) {
      throw Exception('未配置 OpenAI');
    }

    final operationId =
        'openai_stream_${DateTime.now().microsecondsSinceEpoch}_${_backgroundRequestSeq++}';
    try {
      final uri = buildOpenAiEndpointUri(cfg.baseUrl, '/v1/chat/completions');
      final modelName = (model != null && model.trim().isNotEmpty)
          ? model.trim()
          : (cfg.selectedModel.trim().isNotEmpty
              ? cfg.selectedModel.trim()
              : 'grok-imagine-0.9');

      debugPrint('🎨 ========== 流式图片生成请求 ==========');
      debugPrint('📍 API 地址: $uri');
      debugPrint('🤖 模型: $modelName | 数量: $n');

      final requestBody = {
        'messages': [
          {
            'role': 'user',
            'content': '生成图片：$prompt',
          }
        ],
        'model': modelName,
        'stream': true,
        'stream_options': {
          'include_usage': true,
        },
        'temperature': 1,
      };

      final request = http.Request('POST', uri);
      request.headers.addAll({
        'Authorization': 'Bearer ${cfg.apiKey}',
        'Content-Type': 'application/json',
      });
      request.body = jsonEncode(requestBody);

      return await AndroidBackgroundNetworkService.protect(
        operationId,
        () async {
          final streamedResponse = await request.send().timeout(
                const Duration(seconds: 300),
              );

          debugPrint('📥 响应状态码: ${streamedResponse.statusCode}');

          if (streamedResponse.statusCode != 200) {
            final errorBody = await streamedResponse.stream.bytesToString();
            final errorMsg =
                openAiErrorMessage(errorBody, streamedResponse.statusCode);
            debugPrint('❌ 错误响应体: $errorMsg');
            throw _ImageApiHttpException(
              streamedResponse.statusCode,
              '流式图片生成失败: $errorMsg',
            );
          }

          final imageUrls = <String>[];
          final seen = <String>{};
          final contentBuffer = StringBuffer();
          final rawLines = <String>[];

          void addImageUrls(Iterable<String> candidates) {
            for (final candidate in candidates) {
              if (candidate.isNotEmpty && seen.add(candidate)) {
                imageUrls.add(candidate);
              }
            }
          }

          // 按行流式解码，避免跨 chunk 拆分 JSON 或 UTF-8 字符
          final lineStream = const Utf8Decoder(allowMalformed: true)
              .bind(streamedResponse.stream)
              .transform(const LineSplitter());

          await for (final rawLine in lineStream) {
            final line = rawLine.trim();
            if (line.isEmpty) continue;
            rawLines.add(line);

            String dataStr = line;
            if (line.startsWith('data:')) {
              dataStr = line.substring(5).trim();
            } else if (!line.startsWith('{')) {
              continue;
            }
            if (dataStr == '[DONE]') continue;

            final data = tryDecodeJsonObject(dataStr);
            if (data == null) continue;

            // 先尝试直接从帧中提取结构化图片（如 delta.images / content 数组 / data 数组）
            addImageUrls(extractGeneratedImageUrls(data));

            // 同时累积文本 delta，流结束后统一提取 Markdown/URL/DataURI
            final choices = asJsonList(data['choices']);
            if (choices != null && choices.isNotEmpty) {
              final first = asJsonMap(choices[0]);
              final delta = asJsonMap(first?['delta']);
              final deltaContent = delta?['content'];
              if (deltaContent is String) {
                contentBuffer.write(deltaContent);
              }
              final msg = asJsonMap(first?['message']);
              final msgContent = msg?['content'];
              if (msgContent is String) {
                contentBuffer.write(msgContent);
              }
            }
          }

          final accumulated = contentBuffer.toString();
          if (accumulated.isNotEmpty) {
            addImageUrls(extractImageUrlsFromText(accumulated));
          }

          // 若响应实际非 SSE 格式（如整段多行 JSON），兜底按整体文本解析一次
          if (imageUrls.isEmpty && rawLines.isNotEmpty) {
            final fullBody = rawLines.join('\n');
            final fallbackJson = tryDecodeJsonObject(fullBody);
            if (fallbackJson != null) {
              addImageUrls(extractGeneratedImageUrls(fallbackJson));
            }
          }

          if (imageUrls.isEmpty) {
            throw const FormatException('未能从响应中提取到图片URL');
          }

          debugPrint('🎉 流式接口成功提取 ${imageUrls.length} 张图片');
          return imageUrls;
        },
        title: 'StarBank AI',
        text: '正在流式生成图片',
      );
    } catch (e, stackTrace) {
      debugPrint('❌ ========== 流式图片生成失败 ==========');
      debugPrint('错误: $e');
      debugPrint('堆栈: $stackTrace');
      rethrow;
    }
  }

  /// 解析 API 响应体，兼容标准 JSON 和 SSE 格式
  /// 某些 API 提供商即使 stream=false 也可能返回 SSE 格式
  Map<String, dynamic> _requireChatMessage(Map<String, dynamic> data) {
    final message = extractChatCompletionMessage(data);
    if (message == null) {
      throw const FormatException('AI 响应缺少 choices/message 字段');
    }
    return message;
  }

  String _requireMessageContent(Map<String, dynamic> message) {
    final content = extractMessageContent(message);
    if (content == null) {
      throw const FormatException('AI 响应 message.content 为空');
    }
    return content;
  }

  String _requireChatContent(Map<String, dynamic> data) {
    final content = extractChatCompletionContent(data);
    if (content == null) {
      throw const FormatException('AI 响应内容为空或格式不正确');
    }
    return content;
  }

  Map<String, dynamic> _parseResponseBody(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('AI 响应体为空');
    }

    // 先尝试直接解析标准 JSON
    final direct = tryDecodeJsonObject(trimmed);
    if (direct != null) {
      return direct;
    }

    // 尝试解析 SSE 格式: 提取 data: 行中的 JSON
    debugPrint('⚠️ 标准 JSON 解析失败，尝试 SSE 格式解析...');
    final lines = trimmed.split('\n');
    Map<String, dynamic>? lastValidData;
    final accumulatedContent = StringBuffer();
    final accumulatedImages = <dynamic>[];
    final accumulatedParts = <dynamic>[];

    for (var line in lines) {
      line = line.trim();
      if (line.isEmpty || line == 'data: [DONE]' || line == 'data:[DONE]') {
        continue;
      }

      String dataStr = line;
      if (line.startsWith('data:')) {
        dataStr = line.substring(5).trim();
      }

      try {
        final parsed = tryDecodeJsonObject(dataStr);
        if (parsed == null) continue;

        // 若 SSE 直接携带了标准图片 data 数组
        final dataList = asJsonList(parsed['data']);
        if (dataList != null && dataList.isNotEmpty) {
          return parsed;
        }

        final choices = asJsonList(parsed['choices']);
        if (choices != null && choices.isNotEmpty) {
          final choice = asJsonMap(choices[0]);
          if (choice == null) continue;
          // 检查是否为流式 delta 格式
          if (choice.containsKey('delta')) {
            final delta = asJsonMap(choice['delta']);
            final deltaContent = delta?['content'];
            if (deltaContent is String && deltaContent.isNotEmpty) {
              accumulatedContent.write(deltaContent);
            } else if (deltaContent is List) {
              accumulatedParts.addAll(deltaContent);
            }
            final deltaImages = asJsonList(delta?['images']);
            if (deltaImages != null && deltaImages.isNotEmpty) {
              accumulatedImages.addAll(deltaImages);
            }
            lastValidData = parsed;
          } else {
            // 非流式格式，直接返回
            return parsed;
          }
        }
      } catch (_) {
        // 跳过无法解析的行
      }
    }

    final text = accumulatedContent.toString();
    if (lastValidData != null &&
        (text.isNotEmpty ||
            accumulatedImages.isNotEmpty ||
            accumulatedParts.isNotEmpty)) {
      debugPrint(
          '✅ SSE 流式数据解析成功，文本长度: ${text.length}, 图片项: ${accumulatedImages.length}');
      final dynamic mergedContent = accumulatedParts.isNotEmpty
          ? <dynamic>[
              if (text.isNotEmpty) {'type': 'text', 'text': text},
              ...accumulatedParts,
            ]
          : text;
      return {
        'id': lastValidData['id'],
        'object': 'chat.completion',
        'choices': [
          {
            'index': 0,
            'message': {
              'role': 'assistant',
              'content': mergedContent,
              if (accumulatedImages.isNotEmpty) 'images': accumulatedImages,
            },
            'finish_reason': 'stop',
          }
        ],
      };
    }

    // 最终兜底：抛出有意义的错误
    throw FormatException(
      '无法解析 API 响应: 既非标准 JSON 也非有效 SSE 格式\n'
      '响应内容前100字符: ${trimmed.substring(0, trimmed.length > 100 ? 100 : trimmed.length)}',
    );
  }
}

/// 生图 HTTP 状态异常（用于判断是否适合触发跨端点回退）
class _ImageApiHttpException implements Exception {
  final int statusCode;
  final String message;

  const _ImageApiHttpException(this.statusCode, this.message);

  @override
  String toString() => message;
}
