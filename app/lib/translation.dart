/// Auto-translate support for news content.
///
/// Uses Google Translate API (free unofficial endpoint) or can be swapped for
/// other providers (DeepL, LibreTranslate, etc.). All translations are cached
/// locally to avoid duplicate API calls.
library;

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'storage.dart';

/// Translation result.
class TranslationResult {
  const TranslationResult({
    required this.translatedText,
    required this.detectedLanguage,
    required this.sourceText,
    required this.targetLanguage,
  });

  final String translatedText;
  final String detectedLanguage;
  final String sourceText;
  final String targetLanguage;
}

/// Translation service with multiple provider support.
abstract class TranslationService {
  Future<TranslationResult?> translate(String text, {String targetLanguage = 'en'});
  String get providerName;
}

/// Google Translate (unofficial free endpoint).
class GoogleTranslationService implements TranslationService {
  GoogleTranslationService({this.cache});

  final KeyValueStore? cache;
  static const _endpoint = 'https://translate.googleapis.com/translate_a/single';

  @override
  String get providerName => 'Google Translate';

  @override
  Future<TranslationResult?> translate(String text, {String targetLanguage = 'en'}) async {
    if (text.trim().isEmpty) return null;
    
    final cacheKey = 'translate|$targetLanguage|${text.hashCode}';
    if (cache != null) {
      final cached = await cache!.get(cacheKey);
      if (cached != null) {
        try {
          final data = jsonDecode(cached) as Map<String, dynamic>;
          return TranslationResult(
            translatedText: data['translatedText'] as String,
            detectedLanguage: data['detectedLanguage'] as String,
            sourceText: text,
            targetLanguage: targetLanguage,
          );
        } catch (_) {}
      }
    }

    try {
      final uri = Uri.parse(_endpoint).replace(queryParameters: {
        'client': 'gtx',
        'sl': 'auto',
        'tl': targetLanguage,
        'dt': 't',
        'q': text,
      });
      
      final response = await http.get(uri).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      
      final List<dynamic> data = jsonDecode(response.body);
      if (data.isEmpty || data[0] is! List) return null;
      
      final translations = data[0] as List;
      final translatedText = translations
          .whereType<List>()
          .map((e) => e.firstWhere((x) => x is String, orElse: () => '') as String)
          .join('');
      
      String detectedLang = 'unknown';
      if (data.length > 2 && data[2] is String) {
        detectedLang = data[2] as String;
      }
      
      final result = TranslationResult(
        translatedText: translatedText,
        detectedLanguage: detectedLang,
        sourceText: text,
        targetLanguage: targetLanguage,
      );
      
      if (cache != null) {
        await cache!.write(cacheKey, jsonEncode({
          'translatedText': translatedText,
          'detectedLanguage': detectedLang,
        }));
      }
      
      return result;
    } catch (_) {
      return null;
    }
  }
}

/// LibreTranslate (self-hosted or public instance).
class LibreTranslationService implements TranslationService {
  LibreTranslationService({this.baseUrl = 'https://libretranslate.de', this.apiKey, this.cache});

  final String baseUrl;
  final String? apiKey;
  final KeyValueStore? cache;

  @override
  String get providerName => 'LibreTranslate';

  @override
  Future<TranslationResult?> translate(String text, {String targetLanguage = 'en'}) async {
    if (text.trim().isEmpty) return null;
    
    try {
      final uri = Uri.parse('$baseUrl/translate');
      final body = {
        'q': text,
        'source': 'auto',
        'target': targetLanguage,
        'format': 'text',
        if (apiKey != null) 'api_key': apiKey,
      };
      
      final response = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ).timeout(const Duration(seconds: 15));
      
      if (response.statusCode != 200) return null;
      
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final translatedText = data['translatedText'] as String?;
      final detectedLang = data['detectedLanguage'] as String? ?? 'unknown';
      
      if (translatedText == null || translatedText.isEmpty) return null;
      
      return TranslationResult(
        translatedText: translatedText,
        detectedLanguage: detectedLang,
        sourceText: text,
        targetLanguage: targetLanguage,
      );
    } catch (_) {
      return null;
    }
  }
}

/// No-op translation service (disabled).
class NoopTranslationService implements TranslationService {
  const NoopTranslationService();

  @override
  String get providerName => 'Disabled';

  @override
  Future<TranslationResult?> translate(String text, {String targetLanguage = 'en'}) async => null;
}

/// Translation manager with settings and caching.
class TranslationManager {
  TranslationManager({
    required this.prefs,
    TranslationService? service,
  }) : _service = service ?? const NoopTranslationService() {
    _loadSettings();
  }

  final LocalPrefs prefs;
  TranslationService _service;
  bool _enabled = false;
  String _targetLanguage = 'en';
  String _provider = 'none';

  bool get enabled => _enabled;
  String get targetLanguage => _targetLanguage;
  String get provider => _provider;
  TranslationService get service => _service;

  Future<void> _loadSettings() async {
    _enabled = (await prefs._store.get('translate_enabled')) == '1';
    _targetLanguage = await prefs._store.get('translate_target_lang') ?? 'en';
    _provider = await prefs._store.get('translate_provider') ?? 'none';
    _initService();
  }

  void _initService() {
    final cache = PrefsKeyValueStore();
    switch (_provider) {
      case 'google':
        _service = GoogleTranslationService(cache: cache);
        break;
      case 'libre':
        _service = LibreTranslationService(cache: cache);
        break;
      default:
        _service = const NoopTranslationService();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    await prefs._store.write('translate_enabled', enabled ? '1' : null);
  }

  Future<void> setTargetLanguage(String lang) async {
    _targetLanguage = lang;
    await prefs._store.write('translate_target_lang', lang);
  }

  Future<void> setProvider(String provider) async {
    _provider = provider;
    await prefs._store.write('translate_provider', provider);
    _initService();
  }

  /// Translate text if enabled and text is not already in target language.
  Future<TranslationResult?> maybeTranslate(String text) async {
    if (!_enabled || text.trim().isEmpty) return null;
    
    // Simple heuristic: if text is mostly ASCII, it might already be English
    final asciiRatio = text.runes.where((r) => r < 128).length / text.length;
    if (asciiRatio > 0.9 && _targetLanguage == 'en') {
      return null; // Likely already English
    }
    
    return _service.translate(text, targetLanguage: _targetLanguage);
  }

  /// Translate multiple texts in batch (sequential with small delay to respect rate limits).
  Future<List<TranslationResult?>> translateBatch(List<String> texts) async {
    final results = <TranslationResult?>[];
    for (final text in texts) {
      results.add(await maybeTranslate(text));
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return results;
  }
}
