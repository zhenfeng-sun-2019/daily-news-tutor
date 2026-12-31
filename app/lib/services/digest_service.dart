import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/news_models.dart';

class DigestService {
  static const String _owner = 'zhenfeng-sun-2019';
  static const String _repo = 'daily-news-tutor';
  static const String _branch = 'data';
  static const String _host = 'raw.githubusercontent.com';

  static Uri buildDataUri(String relativePath, {String lang = 'zh'}) {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final prefix = (lang == 'ja' || lang == 'en') ? 'data/$lang' : 'data';
    return Uri.https(
      _host,
      '/$_owner/$_repo/$_branch/$prefix/$relativePath',
      {'t': ts},
    );
  }

  static String buildDataUrl(String relativePath, {String lang = 'zh'}) {
    return buildDataUri(relativePath, lang: lang).toString();
  }

  Future<NewsDigest> fetchLatestDigest({String lang = 'zh'}) async {
    final res = await http
        .get(buildDataUri('latest.json', lang: lang))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}：无法读取 latest.json（lang=$lang）');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return NewsDigest.fromJson(decoded);
  }

  Future<DomainTimings?> fetchTimings(String relativePath, {String lang = 'zh'}) async {
    try {
      final res = await http
          .get(buildDataUri(relativePath, lang: lang))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      return DomainTimings.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<DebugRawDigest> fetchDebugRaw({String lang = 'zh'}) async {
    final res = await http
        .get(buildDataUri('debug_raw.json', lang: lang))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}：暂未找到 debug_raw.json（lang=$lang）');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return DebugRawDigest.fromJson(decoded);
  }
}
