import 'package:flutter_test/flutter_test.dart';
import 'package:star_bank/services/openai_service.dart';
import 'package:star_bank/services/update_service.dart';

void main() {
  group('OpenAIService 模型识别与推荐', () {
    test('recognizes image2.5 / image2.6 and legacy image models', () {
      expect(OpenAIService.isImageModelName('gpt-image-2.5'), isTrue);
      expect(OpenAIService.isImageModelName('gpt-image-2.5-flare'), isTrue);
      expect(OpenAIService.isImageModelName('gpt-image-2.6-sunburst'), isTrue);
      expect(OpenAIService.isImageModelName('image2.5'), isTrue);
      expect(OpenAIService.isImageModelName('Image2.6'), isTrue);
      expect(OpenAIService.isImageModelName('dall-e-3'), isTrue);
      expect(OpenAIService.isImageModelName('grok-imagine-0.9'), isTrue);
      expect(OpenAIService.isImageModelName('gpt-4o-mini'), isFalse);
    });

    test('picks recommended image model prioritizing 2.6 then 2.5', () {
      expect(
        OpenAIService.pickRecommendedImageModel([
          'gpt-4o',
          'gpt-image-2.5-flare',
          'gpt-image-2.6-flare',
        ]),
        'gpt-image-2.6-flare',
      );
      expect(
        OpenAIService.pickRecommendedImageModel([
          'gpt-4o',
          'dall-e-3',
          'gpt-image-2.5',
        ]),
        'gpt-image-2.5',
      );
    });
  });

  group('ReleaseInfo ABI 匹配选择', () {
    final sampleReleaseJson = {
      'tag_name': 'v2.7.33+135-20261130',
      'name': 'Star Bank 2.7.33+135',
      'body': 'notes',
      'published_at': '2026-11-30T00:00:00Z',
      'assets': [
        {
          'name': 'star-bank-2.7.33+135-armeabi-v7a.apk',
          'browser_download_url': 'https://example.com/v7a.apk',
        },
        {
          'name': 'star-bank-2.7.33+135-arm64-v8a.apk',
          'browser_download_url': 'https://example.com/arm64.apk',
        },
      ],
    };

    test('selects matching ABI APK by device preference', () {
      final arm64Release = ReleaseInfo.fromJson(
        sampleReleaseJson,
        preferredAbis: const ['arm64-v8a', 'armeabi-v7a'],
      );
      expect(arm64Release.downloadUrl, 'https://example.com/arm64.apk');

      final v7aRelease = ReleaseInfo.fromJson(
        sampleReleaseJson,
        preferredAbis: const ['armeabi-v7a'],
      );
      expect(v7aRelease.downloadUrl, 'https://example.com/v7a.apk');
    });

    test('falls back to arm64 or universal APK when preferredAbis is empty',
        () {
      final fallback = ReleaseInfo.fromJson(sampleReleaseJson);
      expect(fallback.downloadUrl, 'https://example.com/arm64.apk');
    });
  });
}
