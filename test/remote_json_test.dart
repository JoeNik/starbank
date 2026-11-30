import 'package:flutter_test/flutter_test.dart';
import 'package:star_bank/utils/remote_json.dart';

void main() {
  group('tryDecodeJson', () {
    test('returns null for empty or invalid body', () {
      expect(tryDecodeJson(null), isNull);
      expect(tryDecodeJson(''), isNull);
      expect(tryDecodeJson('   '), isNull);
      expect(tryDecodeJson('not-json'), isNull);
      expect(tryDecodeJson('{'), isNull);
    });

    test('decodes object and list', () {
      expect(tryDecodeJsonObject('{"a":1}')?['a'], 1);
      expect(tryDecodeJsonList('[1,2,3]'), [1, 2, 3]);
      expect(tryDecodeJsonObject('[]'), isNull);
      expect(tryDecodeJsonList('{}'), isNull);
    });
  });

  group('chat completion extractors', () {
    test('extracts plain content', () {
      final data = {
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': 'hello',
            }
          }
        ]
      };
      expect(extractChatCompletionContent(data), 'hello');
    });

    test('extracts multi-part content', () {
      final data = {
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'part-a'},
                {'type': 'text', 'text': 'part-b'},
              ],
            }
          }
        ]
      };
      expect(extractChatCompletionContent(data), 'part-apart-b');
    });

    test('returns null when choices missing or empty', () {
      expect(extractChatCompletionContent({}), isNull);
      expect(extractChatCompletionContent({'choices': []}), isNull);
      expect(
        extractChatCompletionContent({
          'choices': [
            {'message': {}}
          ]
        }),
        isNull,
      );
    });
  });

  group('image payload', () {
    test('extracts url and base64', () {
      final urls = extractImagePayloadUrls({
        'data': [
          {'url': 'https://example.com/a.png'},
          {'b64_json': 'abc'},
        ]
      });
      expect(urls, [
        'https://example.com/a.png',
        'data:image/png;base64,abc',
      ]);
    });

    test('throws when data missing or empty', () {
      expect(() => extractImagePayloadUrls({}), throwsFormatException);
      expect(() => extractImagePayloadUrls({'data': []}), throwsFormatException);
    });
  });

  group('buildOpenAiEndpointUri', () {
    test('normalizes baseUrl with or without /v1 and trailing slashes', () {
      expect(
        buildOpenAiEndpointUri('https://example.com', '/v1/images/generations')
            .toString(),
        'https://example.com/v1/images/generations',
      );
      expect(
        buildOpenAiEndpointUri('https://example.com/', 'v1/models').toString(),
        'https://example.com/v1/models',
      );
      expect(
        buildOpenAiEndpointUri('https://example.com/v1', '/v1/images/generations')
            .toString(),
        'https://example.com/v1/images/generations',
      );
      expect(
        buildOpenAiEndpointUri('https://example.com/v1/', 'chat/completions')
            .toString(),
        'https://example.com/v1/chat/completions',
      );
    });
  });

  group('extractGeneratedImageUrls', () {
    test('extracts gpt-image-2.5/2.6 images/generations b64_json with mime', () {
      final urls = extractGeneratedImageUrls({
        'created': 1796029395,
        'data': [
          {'b64_json': 'iVBORw0KGgoAAAANSUhEUg=='},
          {'b64_json': '/9j/4AAQSkZJRgABAQ=='},
        ],
      });
      expect(urls, [
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==',
        'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQ==',
      ]);
    });

    test('extracts markdown image url from chat/completions content', () {
      final urls = extractGeneratedImageUrls({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content':
                  '![image](https://example.com/v1/files/image?id=abc123)',
            }
          }
        ]
      });
      expect(urls, ['https://example.com/v1/files/image?id=abc123']);
    });

    test('does not duplicate markdown data URI images', () {
      const dataUri = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==';
      final urls = extractImageUrlsFromText('![img]($dataUri)');
      expect(urls, [dataUri]);
    });

    test('extracts message.images and multipart content image_url', () {
      final urls = extractGeneratedImageUrls({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'done'},
                {
                  'type': 'image_url',
                  'image_url': {'url': 'https://example.com/part.webp'}
                }
              ],
              'images': [
                {
                  'type': 'image_url',
                  'image_url': {'url': 'data:image/png;base64,iVBORw0K=='}
                }
              ],
            }
          }
        ]
      });
      expect(urls, [
        'data:image/png;base64,iVBORw0K==',
        'https://example.com/part.webp',
      ]);
    });

    test('extracts Gemini candidates inlineData and Responses output', () {
      final geminiUrls = extractGeneratedImageUrls({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'inlineData': {
                    'mimeType': 'image/webp',
                    'data': 'UklGRg==',
                  }
                }
              ]
            }
          }
        ]
      });
      expect(geminiUrls, ['data:image/webp;base64,UklGRg==']);

      final responsesUrls = extractGeneratedImageUrls({
        'output': [
          {
            'type': 'image_generation_call',
            'output_format': 'png',
            'result': 'iVBORw0KGgoAAAANSUhEUg=='
          }
        ]
      });
      expect(responsesUrls, ['data:image/png;base64,iVBORw0KGgoAAAANSUhEUg==']);
    });
  });

  group('openAiErrorMessage', () {
    test('reads nested error message and falls back for empty body', () {
      expect(
        openAiErrorMessage('{"error":{"message":"bad key"}}', 401),
        'bad key',
      );
      expect(openAiErrorMessage('', 500), '请求失败: 500');
      expect(openAiErrorMessage(null, 502), '请求失败: 502');
    });
  });
}
