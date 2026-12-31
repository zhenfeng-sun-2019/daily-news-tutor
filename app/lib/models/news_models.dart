const List<String> kDomainOrder = [
  'tech_ai',
  'business',
  'lifestyle',
  'culture_sports',
];

const Map<String, String> kDomainLabels = {
  'tech_ai': '科技AI',
  'business': '财经商业',
  'lifestyle': '社会生活',
  'culture_sports': '文化体育',
};

const Map<String, String> kDomainLabelsJa = {
  'tech_ai': 'テクノロジー・AI',
  'business': '経済・ビジネス',
  'lifestyle': '社会・くらし',
  'culture_sports': '文化・スポーツ',
};

const Map<String, String> kDomainLabelsEn = {
  'tech_ai': 'Tech & AI',
  'business': 'Business',
  'lifestyle': 'Lifestyle & Science',
  'culture_sports': 'Culture & Sports',
};

String domainLabelFor(String key, String lang) {
  if (lang == 'ja') {
    return kDomainLabelsJa[key] ?? kDomainLabels[key] ?? key;
  }
  if (lang == 'en') {
    return kDomainLabelsEn[key] ?? kDomainLabels[key] ?? key;
  }
  return kDomainLabels[key] ?? key;
}

class NewsSource {
  const NewsSource({required this.name, required this.url});

  final String name;
  final String url;

  factory NewsSource.fromJson(Map<String, dynamic> json) {
    return NewsSource(
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
    );
  }
}

class AudioInfo {
  const AudioInfo({
    required this.status,
    this.audioUrl,
    this.timingsUrl,
    this.voice,
  });

  final String status;
  final String? audioUrl;
  final String? timingsUrl;
  final String? voice;

  bool get isReady => status == 'ready' && audioUrl != null && audioUrl!.isNotEmpty;

  factory AudioInfo.fromJson(Map<String, dynamic> json) {
    final url = (json['audio_url'] ?? json['normal_url'])?.toString();
    final timings = json['timings_url']?.toString();
    return AudioInfo(
      status: (json['status'] ?? '').toString(),
      audioUrl: (url != null && url.isNotEmpty) ? url : null,
      timingsUrl: (timings != null && timings.isNotEmpty) ? timings : null,
      voice: json['voice']?.toString(),
    );
  }
}

class DomainItem {
  const DomainItem({
    required this.domainKey,
    required this.headline,
    required this.sentence,
    required this.summary,
    this.coachTip,
    required this.sources,
    this.audio,
  });

  final String domainKey;
  final String headline;
  final String sentence;
  final String summary;
  final String? coachTip;
  final List<NewsSource> sources;
  final AudioInfo? audio;

  String get label => kDomainLabels[domainKey] ?? domainKey;

  String get badgeText {
    if (headline.isNotEmpty && headline != sentence) {
      return '$label · $headline';
    }
    return label;
  }

  factory DomainItem.fromJson(String domainKey, Map<String, dynamic> json) {
    final headline = (json['headline'] ?? '').toString().trim();
    final sentenceRaw = (json['sentence'] ?? headline).toString().trim();
    final summaryRaw = (json['summary'] ?? json['digest'] ?? '').toString().trim();
    final tipRaw = json['coach_tip']?.toString().trim();
    final sourcesJson = json['sources'];
    final sources = sourcesJson is List
        ? sourcesJson
            .whereType<Map<String, dynamic>>()
            .map(NewsSource.fromJson)
            .toList()
        : <NewsSource>[];
    final audioJson = json['audio'];

    return DomainItem(
      domainKey: domainKey,
      headline: headline,
      sentence: sentenceRaw.isNotEmpty ? sentenceRaw : headline,
      summary: summaryRaw,
      coachTip: (tipRaw != null && tipRaw.isNotEmpty) ? tipRaw : null,
      sources: sources,
      audio: audioJson is Map<String, dynamic> ? AudioInfo.fromJson(audioJson) : null,
    );
  }
}

class NewsDigest {
  const NewsDigest({
    required this.date,
    required this.mode,
    required this.domainKeys,
    required this.itemsByDomain,
  });

  final String date;
  final String mode;
  final List<String> domainKeys;
  final Map<String, DomainItem?> itemsByDomain;

  factory NewsDigest.fromJson(Map<String, dynamic> json) {
    final domainsRaw = json['domains'];
    final domainsMap = domainsRaw is Map<String, dynamic>
        ? domainsRaw
        : <String, dynamic>{};

    final ordered = <String>[
      ...kDomainOrder,
      ...domainsMap.keys.where((k) => !kDomainOrder.contains(k)),
    ];

    final items = <String, DomainItem?>{};
    for (final key in ordered) {
      final list = domainsMap[key];
      if (list is List && list.isNotEmpty && list.first is Map<String, dynamic>) {
        items[key] = DomainItem.fromJson(key, list.first as Map<String, dynamic>);
      } else {
        items[key] = null;
      }
    }

    return NewsDigest(
      date: (json['date'] ?? '').toString(),
      mode: (json['mode'] ?? '-').toString(),
      domainKeys: ordered,
      itemsByDomain: items,
    );
  }
}

class AudioTimingEvent {
  const AudioTimingEvent({
    required this.text,
    required this.t,
    required this.d,
  });

  final String text;
  final double t;
  final double d;

  factory AudioTimingEvent.fromJson(Map<String, dynamic> json) {
    return AudioTimingEvent(
      text: (json['text'] ?? '').toString(),
      t: (json['t'] as num?)?.toDouble() ?? 0.0,
      d: (json['d'] as num?)?.toDouble() ?? 0.12,
    );
  }
}

class DomainTimings {
  const DomainTimings({required this.normalEvents});

  final List<AudioTimingEvent> normalEvents;

  factory DomainTimings.fromJson(Map<String, dynamic> json) {
    final normal = json['normal'];
    final rawEvents = (normal is Map<String, dynamic>) ? normal['events'] : null;
    final events = rawEvents is List
        ? rawEvents
            .whereType<Map<String, dynamic>>()
            .map(AudioTimingEvent.fromJson)
            .where((e) => e.text.trim().isNotEmpty)
            .toList()
        : <AudioTimingEvent>[];
    return DomainTimings(normalEvents: events);
  }
}

class RawCandidate {
  const RawCandidate({
    required this.title,
    required this.url,
    required this.source,
    required this.published,
    this.summary,
  });

  final String title;
  final String url;
  final String source;
  final String published;
  final String? summary;

  factory RawCandidate.fromJson(Map<String, dynamic> json) {
    return RawCandidate(
      title: (json['title'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      source: (json['source'] ?? '').toString(),
      published: (json['published'] ?? '').toString(),
      summary: json['summary']?.toString(),
    );
  }
}

class RawDebugBucket {
  const RawDebugBucket({
    required this.label,
    required this.candidates,
  });

  final String label;
  final List<RawCandidate> candidates;
}

class DebugRawDigest {
  const DebugRawDigest({
    required this.date,
    required this.totalCandidates,
    required this.countsByDomain,
    required this.buckets,
  });

  final String date;
  final int totalCandidates;
  final Map<String, int> countsByDomain;
  final List<RawDebugBucket> buckets;

  factory DebugRawDigest.fromJson(Map<String, dynamic> json) {
    final countsRaw = json['counts_by_domain'];
    final counts = <String, int>{};
    if (countsRaw is Map<String, dynamic>) {
      for (final e in countsRaw.entries) {
        counts[e.key] = (e.value as num?)?.toInt() ?? 0;
      }
    }

    final domainsRaw = json['domains'];
    final buckets = <RawDebugBucket>[];
    if (domainsRaw is Map<String, dynamic>) {
      for (final entry in domainsRaw.entries) {
        final bucketJson = entry.value;
        if (bucketJson is! Map<String, dynamic>) continue;
        final listRaw = bucketJson['candidates'];
        final candidates = listRaw is List
            ? listRaw
                .whereType<Map<String, dynamic>>()
                .map(RawCandidate.fromJson)
                .toList()
            : <RawCandidate>[];
        if (candidates.isEmpty) continue;
        buckets.add(RawDebugBucket(
          label: (bucketJson['label'] ?? kDomainLabels[entry.key] ?? entry.key).toString(),
          candidates: candidates,
        ));
      }
    }

    return DebugRawDigest(
      date: (json['date'] ?? '').toString(),
      totalCandidates: (json['total_candidates'] as num?)?.toInt() ?? 0,
      countsByDomain: counts,
      buckets: buckets,
    );
  }
}
