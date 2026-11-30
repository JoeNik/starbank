/// Safe helpers for decoding and reading remote JSON payloads.
///
/// Used by network-facing services to avoid crashes when the remote body is
/// empty, non-JSON, or missing expected fields.
library;

import 'dart:convert';

/// Decodes a JSON body. Returns null for empty / invalid / non-decodable input.
dynamic tryDecodeJson(String? body) {
  if (body == null) return null;
  final trimmed = body.trim();
  if (trimmed.isEmpty) return null;
  try {
    return jsonDecode(trimmed);
  } catch (_) {
    return null;
  }
}

/// Decodes a JSON object. Returns null when body is empty, invalid, or not a Map.
Map<String, dynamic>? tryDecodeJsonObject(String? body) {
  return asJsonMap(tryDecodeJson(body));
}

/// Decodes a JSON array. Returns null when body is empty, invalid, or not a List.
List<dynamic>? tryDecodeJsonList(String? body) {
  return asJsonList(tryDecodeJson(body));
}

Map<String, dynamic>? asJsonMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return null;
}

List<dynamic>? asJsonList(dynamic value) {
  if (value is List) return value;
  return null;
}

String? asNonEmptyString(dynamic value) {
  if (value == null) return null;
  final text = value is String ? value.trim() : value.toString().trim();
  if (text.isEmpty || text == 'null') return null;
  return text;
}

/// Reads a nested path of maps, e.g. `readJsonPath(data, ['error', 'message'])`.
dynamic readJsonPath(dynamic root, List<Object> path) {
  dynamic current = root;
  for (final key in path) {
    if (current is Map && key is String) {
      current = current[key];
      continue;
    }
    if (current is List && key is int) {
      if (key < 0 || key >= current.length) return null;
      current = current[key];
      continue;
    }
    return null;
  }
  return current;
}

/// Extracts OpenAI-compatible `choices[0].message` from a chat completion body.
Map<String, dynamic>? extractChatCompletionMessage(Map<String, dynamic> data) {
  final choices = asJsonList(data['choices']);
  if (choices == null || choices.isEmpty) return null;
  final first = asJsonMap(choices.first);
  if (first == null) return null;
  return asJsonMap(first['message']);
}

/// Extracts assistant text content from a chat completion message map.
///
/// Supports plain string content and multi-part content arrays used by some
/// OpenAI-compatible providers.
String? extractMessageContent(Map<String, dynamic> message) {
  final content = message['content'];
  if (content is String) {
    return content;
  }
  if (content is List) {
    final buffer = StringBuffer();
    for (final part in content) {
      if (part is String) {
        buffer.write(part);
        continue;
      }
      final partMap = asJsonMap(part);
      if (partMap == null) continue;
      final type = partMap['type']?.toString();
      if (type == null || type == 'text' || type == 'output_text') {
        final text = partMap['text'] ?? partMap['content'];
        if (text != null) buffer.write(text.toString());
      }
    }
    final text = buffer.toString();
    return text.isEmpty ? null : text;
  }
  return null;
}

/// Extracts assistant text from a full chat completion response body.
String? extractChatCompletionContent(Map<String, dynamic> data) {
  final message = extractChatCompletionMessage(data);
  if (message == null) return null;
  return extractMessageContent(message);
}

/// Builds a human-readable error message from an OpenAI-style error body.
String openAiErrorMessage(String? body, int statusCode) {
  final map = tryDecodeJsonObject(body);
  if (map != null) {
    final nested = readJsonPath(map, ['error', 'message']);
    final direct = map['message'];
    final msg = asNonEmptyString(nested) ?? asNonEmptyString(direct);
    if (msg != null) return msg;
  }
  if (body != null && body.trim().isNotEmpty) {
    final preview = body.trim();
    final short =
        preview.length > 200 ? '${preview.substring(0, 200)}...' : preview;
    return '请求失败: $statusCode $short';
  }
  return '请求失败: $statusCode';
}

/// 规范化 OpenAI 兼容接口的基础地址并拼接目标端点。
///
/// 兼容用户填写 `https://example.com`、`https://example.com/`、
/// `https://example.com/v1` 或 `https://example.com/v1/` 等形式，
/// 避免出现 `//v1` 或 `/v1/v1/...` 重复路径。
Uri buildOpenAiEndpointUri(String baseUrl, String endpointPath) {
  final cleanedBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  var cleanedPath = endpointPath.trim().replaceAll(RegExp(r'^/+'), '');

  // 若未显式携带 v1/ 前缀，默认归入 v1/ 下
  if (!cleanedPath.startsWith('v1/') && cleanedPath != 'v1') {
    cleanedPath = 'v1/$cleanedPath';
  }

  // 若 baseUrl 末尾已包含 /v1，则剥离 endpointPath 中的 v1/ 前缀避免重复
  final baseEndsWithV1 =
      RegExp(r'/v1$', caseSensitive: false).hasMatch(cleanedBase);
  if (baseEndsWithV1 && cleanedPath.startsWith('v1/')) {
    cleanedPath = cleanedPath.substring(3);
  }

  return Uri.parse('$cleanedBase/$cleanedPath');
}

/// 根据 Base64 内容头或格式提示构造合法的 `data:image/...;base64,...` URI。
String buildBase64ImageDataUri(String base64OrDataUri, {String? formatHint}) {
  final trimmed = base64OrDataUri.trim();
  if (trimmed.startsWith('data:image/')) {
    return trimmed;
  }

  final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
  final mime = _detectImageMimeType(compact, formatHint: formatHint);
  return 'data:$mime;base64,$compact';
}

String _detectImageMimeType(String compactBase64, {String? formatHint}) {
  final hint = formatHint?.trim().toLowerCase();
  if (hint != null && hint.isNotEmpty) {
    switch (hint) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'svg':
      case 'svg+xml':
        return 'image/svg+xml';
      case 'png':
        return 'image/png';
    }
    if (hint.startsWith('image/')) {
      return hint;
    }
  }

  if (compactBase64.startsWith('/9j/')) return 'image/jpeg';
  if (compactBase64.startsWith('UklGR')) return 'image/webp';
  if (compactBase64.startsWith('R0lGOD')) return 'image/gif';
  if (compactBase64.startsWith('PHN2Zy') || compactBase64.startsWith('PD94bW')) {
    return 'image/svg+xml';
  }
  return 'image/png';
}

/// 从任意文本中提取图片 URL 或 Base64 Data URI（保持出现顺序并去重）。
///
/// 支持：
/// - Markdown 图片：`![alt](url 或 data:image/...)`
/// - HTML img 标签：`<img src="...">`
/// - 内联 Base64 Data URI：`data:image/...;base64,...`
/// - 纯图片直链（含常见图片扩展名、`/files/image` 或整段文本本身就是 URL）
List<String> extractImageUrlsFromText(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const [];

  final urls = <String>[];
  final seen = <String>{};

  void addCandidate(String? raw) {
    if (raw == null) return;
    var candidate = raw.trim();
    if (candidate.isEmpty) return;

    // 去除 Markdown 链接末尾附带的标题（如 `https://a.png "title"`）或尖括号 `<...>`
    if (candidate.startsWith('<') && candidate.contains('>')) {
      candidate = candidate.substring(1, candidate.indexOf('>')).trim();
    } else if (!candidate.startsWith('data:')) {
      final spaceIdx = candidate.indexOf(RegExp(r'\s+'));
      if (spaceIdx > 0) {
        candidate = candidate.substring(0, spaceIdx).trim();
      }
    }

    if (candidate.isEmpty) return;
    if (candidate.startsWith('data:image/')) {
      candidate = candidate.replaceAll(RegExp(r'\s+'), '');
    }
    if (seen.add(candidate)) {
      urls.add(candidate);
    }
  }

  // 1. Markdown 图片链接: ![...](...)
  final markdownRegex = RegExp(r'!\[[^\]]*\]\(([^)]+)\)');
  for (final match in markdownRegex.allMatches(trimmed)) {
    addCandidate(match.group(1));
  }

  // 2. HTML <img src="...">
  final htmlImgRegex = RegExp(
    r'''<img\b[^>]*\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  );
  for (final match in htmlImgRegex.allMatches(trimmed)) {
    addCandidate(match.group(1) ?? match.group(2));
  }

  // 3. 文本中直接包含的 data:image/...;base64,...
  final base64Regex =
      RegExp(r'data:image/[a-zA-Z0-9+.-]+;base64,[A-Za-z0-9+/=_-]+');
  for (final match in base64Regex.allMatches(trimmed)) {
    addCandidate(match.group(0));
  }

  // 4. 若尚未提取到图片，尝试识别纯 URL 响应或内嵌图片链接
  if (urls.isEmpty) {
    if (RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(trimmed)) {
      addCandidate(trimmed);
    } else {
      final urlRegex = RegExp(r'''https?://[^\s<>"'`\)\]]+''');
      for (final match in urlRegex.allMatches(trimmed)) {
        final found = match.group(0);
        if (found == null) continue;
        final lower = found.toLowerCase();
        if (lower.contains('/files/image') ||
            RegExp(r'\.(png|jpe?g|webp|gif|bmp)(\?|$)', caseSensitive: false)
                .hasMatch(lower)) {
          addCandidate(found);
        }
      }
    }
  }

  return urls;
}

/// Extracts image URLs / data-URIs from an OpenAI images response body.
List<String> extractImagePayloadUrls(Map<String, dynamic> data) {
  final list = asJsonList(data['data']);
  if (list == null) {
    throw const FormatException('图片响应缺少 data 数组');
  }
  if (list.isEmpty) {
    throw const FormatException('API 返回的 data 数组为空');
  }

  final topFormat = asNonEmptyString(data['output_format']);
  final urls = <String>[];
  for (final item in list) {
    if (item is String) {
      final extracted = _extractImageCandidateString(item, formatHint: topFormat);
      if (extracted != null) {
        urls.add(extracted);
        continue;
      }
    }
    final map = asJsonMap(item);
    if (map == null) {
      throw FormatException('图片响应项格式错误: $item');
    }
    final itemUrls = _extractImageCandidatesFromMap(map, formatHint: topFormat);
    if (itemUrls.isEmpty) {
      throw FormatException('图片响应格式错误: ${jsonEncode(map)}');
    }
    urls.addAll(itemUrls);
  }
  return urls;
}

/// 从多种生图接口响应格式中统一提取图片 URL 或 Base64 Data URI。
///
/// 兼容格式包括：
/// 1. OpenAI `/v1/images/generations` (`data: [{url / b64_json / ...}]`)
/// 2. OpenAI `/v1/chat/completions` (`choices[].message.images`、数组或文本 `content`)
/// 3. OpenAI `/v1/responses` (`output[].result` 或 `output[].content[]`)
/// 4. Gemini 原生或透传格式 (`candidates[].content.parts[].inlineData / inline_data`)
/// 5. 顶层快捷字段 (`images`、`url`、`b64_json`、`image`)
List<String> extractGeneratedImageUrls(Map<String, dynamic> data) {
  final urls = <String>[];
  final seen = <String>{};
  final topFormat = asNonEmptyString(data['output_format']);

  void addAllUnique(Iterable<String> items) {
    for (final item in items) {
      final normalized = item.trim();
      if (normalized.isNotEmpty && seen.add(normalized)) {
        urls.add(normalized);
      }
    }
  }

  // 1. 标准 Images API: data 数组
  final dataList = asJsonList(data['data']);
  if (dataList != null && dataList.isNotEmpty) {
    for (final item in dataList) {
      if (item is String) {
        final single = _extractImageCandidateString(item, formatHint: topFormat);
        if (single != null) addAllUnique([single]);
        continue;
      }
      final map = asJsonMap(item);
      if (map != null) {
        addAllUnique(_extractImageCandidatesFromMap(map, formatHint: topFormat));
      }
    }
  }

  // 2. Chat Completions: choices 数组 (message / delta)
  final choices = asJsonList(data['choices']);
  if (choices != null) {
    for (final rawChoice in choices) {
      final choice = asJsonMap(rawChoice);
      if (choice == null) continue;
      addAllUnique(_extractImageCandidatesFromMap(choice, formatHint: topFormat));

      for (final containerKey in const ['message', 'delta']) {
        final container = asJsonMap(choice[containerKey]);
        if (container != null) {
          addAllUnique(
              _extractFromMessageLikeMap(container, formatHint: topFormat));
        }
      }
    }
  }

  // 3. OpenAI Responses API: output 数组
  final outputs = asJsonList(data['output']);
  if (outputs != null) {
    for (final rawOut in outputs) {
      final outMap = asJsonMap(rawOut);
      if (outMap == null) continue;
      final outType = asNonEmptyString(outMap['type']);
      if (outType == 'image_generation_call') {
        final resultStr = asNonEmptyString(outMap['result']);
        if (resultStr != null) {
          final single = _extractImageCandidateString(
            resultStr,
            formatHint: asNonEmptyString(outMap['output_format']) ?? topFormat,
          );
          addAllUnique([
            single ??
                buildBase64ImageDataUri(
                  resultStr,
                  formatHint:
                      asNonEmptyString(outMap['output_format']) ?? topFormat,
                )
          ]);
        }
      }
      addAllUnique(
          _extractFromMessageLikeMap(outMap, formatHint: topFormat));
    }
  }

  // 4. Gemini 原生 / 中转格式: candidates[].content.parts[]
  final candidates = asJsonList(data['candidates']);
  if (candidates != null) {
    for (final rawCand in candidates) {
      final cand = asJsonMap(rawCand);
      final content = asJsonMap(cand?['content']);
      final parts = asJsonList(content?['parts']);
      if (parts == null) continue;
      for (final part in parts) {
        final partMap = asJsonMap(part);
        if (partMap == null) continue;
        addAllUnique(
            _extractImageCandidatesFromMap(partMap, formatHint: topFormat));
      }
    }
  }

  // 5. 顶层快捷字段兜底 (images / url / image / b64_json)
  final topImages = asJsonList(data['images']);
  if (topImages != null) {
    for (final item in topImages) {
      if (item is String) {
        final single = _extractImageCandidateString(item, formatHint: topFormat);
        if (single != null) addAllUnique([single]);
      } else {
        final map = asJsonMap(item);
        if (map != null) {
          addAllUnique(
              _extractImageCandidatesFromMap(map, formatHint: topFormat));
        }
      }
    }
  }
  addAllUnique(_extractImageCandidatesFromMap(data, formatHint: topFormat));

  return urls;
}

List<String> _extractFromMessageLikeMap(
  Map<String, dynamic> map, {
  String? formatHint,
}) {
  final results = <String>[];

  // message.images / delta.images
  final images = asJsonList(map['images']);
  if (images != null) {
    for (final item in images) {
      if (item is String) {
        final single = _extractImageCandidateString(item, formatHint: formatHint);
        if (single != null) results.add(single);
      } else {
        final itemMap = asJsonMap(item);
        if (itemMap != null) {
          results.addAll(
              _extractImageCandidatesFromMap(itemMap, formatHint: formatHint));
        }
      }
    }
  }

  // message.content / delta.content (String 或多模态 List)
  final content = map['content'];
  if (content is String) {
    results.addAll(extractImageUrlsFromText(content));
  } else if (content is List) {
    for (final part in content) {
      if (part is String) {
        results.addAll(extractImageUrlsFromText(part));
        continue;
      }
      final partMap = asJsonMap(part);
      if (partMap == null) continue;
      results.addAll(
          _extractImageCandidatesFromMap(partMap, formatHint: formatHint));
      final partText =
          asNonEmptyString(partMap['text']) ?? asNonEmptyString(partMap['content']);
      if (partText != null) {
        results.addAll(extractImageUrlsFromText(partText));
      }
    }
  }

  // message 直接带 url / b64_json / inlineData 的情况
  results.addAll(_extractImageCandidatesFromMap(map, formatHint: formatHint));
  return results;
}

List<String> _extractImageCandidatesFromMap(
  Map<String, dynamic> map, {
  String? formatHint,
}) {
  final results = <String>[];
  final effectiveFormat =
      asNonEmptyString(map['output_format']) ??
      asNonEmptyString(map['mimeType']) ??
      asNonEmptyString(map['mime_type']) ??
      formatHint;

  // url 字符串
  final url = asNonEmptyString(map['url']);
  if (url != null) {
    results.add(url);
  }

  // image_url 可能是字符串或 { url: ... }
  final imageUrlRaw = map['image_url'];
  if (imageUrlRaw is String) {
    final single =
        _extractImageCandidateString(imageUrlRaw, formatHint: effectiveFormat);
    if (single != null) results.add(single);
  } else {
    final imageUrlMap = asJsonMap(imageUrlRaw);
    final nestedUrl = asNonEmptyString(imageUrlMap?['url']);
    if (nestedUrl != null) {
      results.add(nestedUrl);
    }
    final nestedB64 = asNonEmptyString(imageUrlMap?['b64_json']);
    if (nestedB64 != null) {
      results.add(
          buildBase64ImageDataUri(nestedB64, formatHint: effectiveFormat));
    }
  }

  // image 字段可能是 URL、Data URI 或 { url / b64_json / data }
  final imageRaw = map['image'];
  if (imageRaw is String) {
    final single =
        _extractImageCandidateString(imageRaw, formatHint: effectiveFormat);
    if (single != null) results.add(single);
  } else {
    final imageMap = asJsonMap(imageRaw);
    if (imageMap != null) {
      results.addAll(_extractImageCandidatesFromMap(imageMap,
          formatHint: effectiveFormat));
    }
  }

  // b64_json / b64 / base64
  final b64 = asNonEmptyString(map['b64_json']) ??
      asNonEmptyString(map['b64']) ??
      asNonEmptyString(map['base64']);
  if (b64 != null) {
    results.add(buildBase64ImageDataUri(b64, formatHint: effectiveFormat));
  }

  // Gemini inlineData / inline_data: { mimeType / mime_type, data }
  for (final inlineKey in const ['inlineData', 'inline_data']) {
    final inlineMap = asJsonMap(map[inlineKey]);
    if (inlineMap != null) {
      final inlineData = asNonEmptyString(inlineMap['data']);
      if (inlineData != null) {
        final inlineMime = asNonEmptyString(inlineMap['mimeType']) ??
            asNonEmptyString(inlineMap['mime_type']) ??
            effectiveFormat;
        results.add(buildBase64ImageDataUri(inlineData, formatHint: inlineMime));
      }
    }
  }

  return results;
}

String? _extractImageCandidateString(String raw, {String? formatHint}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('data:image/')) {
    return trimmed.replaceAll(RegExp(r'\s+'), '');
  }
  if (RegExp(r'^https?://', caseSensitive: false).hasMatch(trimmed)) {
    return trimmed;
  }
  final extracted = extractImageUrlsFromText(trimmed);
  if (extracted.isNotEmpty) {
    return extracted.first;
  }
  // 可能是纯 Base64 字符串（如 Responses API 的 result）
  final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
  if (compact.length > 64 && RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(compact)) {
    return buildBase64ImageDataUri(compact, formatHint: formatHint);
  }
  return null;
}
