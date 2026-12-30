import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/news_models.dart';

class DigestService {
  static const String _owner = 'zhenfeng-sun-2019';
  static const String _repo = 'daily-news-tutor';
  static const String _branch = 'data';
  static const String _host = 'raw.githubusercontent.com';

  static Uri buildDataUri(String relativePath) {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    return Uri.https(
      _host,
      '/$_owner/$_repo/$_branch/data/$relativePath',
      {'t': ts},
    );
  }

  static String buildDataUrl(String relativePath) {
    return buildDataUri(relativePath).toString();
  }

  Future<NewsDigest> fetchLatestDigest() async {
    final res = await http
        .get(buildDataUri('latest.json'))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}：无法读取 latest.json');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return NewsDigest.fromJson(decoded);
  }

  Future<DomainTimings?> fetchTimings(String relativePath) async {
    try {
      final res = await http
          .get(buildDataUri(relativePath))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      return DomainTimings.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<DebugRawDigest> fetchDebugRaw() async {
    final res = await http
        .get(buildDataUri('debug_raw.json'))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}：暂未找到 debug_raw.json');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return DebugRawDigest.fromJson(decoded);
  }
}
