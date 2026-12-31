enum DiffKind { ok, homophone, sub, del, ins }

class DiffToken {
  const DiffToken({
    required this.kind,
    required this.displayChar,
    this.heardChar,
    this.issueIndex,
  });

  final DiffKind kind;
  final String displayChar;
  final String? heardChar;
  final int? issueIndex;
}

class DiffIssue {
  const DiffIssue({
    required this.refChar,
    required this.heardChar,
    required this.section,
    required this.contextSnippet,
  });

  final String refChar;
  final String heardChar;
  final String section;
  final String contextSnippet;
}

class DiffReport {
  const DiffReport({
    required this.accuracyPct,
    required this.okCount,
    required this.totalRefChars,
    required this.subCount,
    required this.delCount,
    required this.insCount,
    required this.homCount,
    required this.titleTokens,
    required this.bodyTokens,
    required this.issues,
    required this.rawTranscript,
  });

  final int accuracyPct;
  final int okCount;
  final int totalRefChars;
  final int subCount;
  final int delCount;
  final int insCount;
  final int homCount;
  final List<DiffToken> titleTokens;
  final List<DiffToken> bodyTokens;
  final List<DiffIssue> issues;
  final String rawTranscript;

  String get praise {
    if (accuracyPct >= 92) return '很稳，吐字很清楚';
    if (accuracyPct >= 80) return '整体清晰，留意标红字';
    return '继续加油，可以放慢再读一遍';
  }
}

class DiffService {
  static final RegExp _ignorable = RegExp(r'[\s\p{P}\p{S}]', unicode: true);
  static final RegExp _cjk = RegExp(r'[\u4e00-\u9fff]');

  static const Map<String, String> _tradToSimp = {
    '馬': '马', '團': '团', '開': '开', '發': '发', '雙': '双', '語': '语',
    '與': '与', '實': '实', '時': '时', '話': '话', '動': '动', '態': '态',
    '圖': '图', '說': '说', '聽': '听', '這': '这', '項': '项', '技': '技',
    '術': '术', '點': '点', '於': '于', '現': '现', '輸': '输', '聲': '声',
    '著': '着', '當': '当', '隨': '随', '進': '进', '復': '复', '傾': '倾',
    '單': '单', '氣': '气', '詞': '词', '斷': '断', '決': '决', '繼': '继',
    '續': '续', '該': '该', '構': '构', '頻': '频', '編': '编', '碼': '码',
    '塊': '块', '組': '组', '處': '处', '機': '机', '對': '对', '戶': '户',
    '來': '来', '將': '将', '問': '问', '設': '设', '備': '备', '體': '体',
    '驗': '验', '變': '变', '徹': '彻', '別': '别', '過': '过', '種': '种',
    '須': '须', '尷': '尴', '員': '员', '會': '会', '國': '国', '經': '经',
    '濟': '济', '業': '业', '學': '学', '習': '习', '練': '练', '讀': '读',
    '寫': '写', '記': '记', '錄': '录', '錯': '错', '準': '准', '確': '确',
    '長': '长', '網': '网', '絡': '络', '電': '电', '腦': '脑', '軟': '软',
    '車': '车', '醫': '医', '藥': '药', '環': '环', '視': '视', '覺': '觉',
    '億': '亿', '萬': '万', '個': '个', '們': '们', '為': '为', '從': '从',
    '運': '运', '產': '产', '價': '价', '資': '资', '訊': '讯', '號': '号',
    '線': '线', '雲': '云', '數': '数', '據': '据', '聯': '联', '統': '统',
    '總': '总', '結': '结', '題': '题', '類': '类', '區': '区', '節': '节',
    '邊': '边', '裏': '里', '裡': '里', '還': '还', '沒': '没', '無': '无',
    '關': '关', '係': '系', '條': '条', '選': '选', '擇': '择', '認': '认',
    '識': '识', '義': '义', '內': '内', '報': '报', '導': '导', '創': '创',
    '協': '协', '議': '议', '規': '规', '則': '则', '標': '标', '誌': '志',
    '顯': '显', '刪': '删', '調': '调', '優': '优', '質': '质', '風': '风',
    '險': '险', '銀': '银', '場': '场', '賣': '卖', '買': '买', '漲': '涨',
    '財': '财', '賽': '赛', '勝': '胜', '敗': '败', '獎': '奖', '館': '馆',
    '藝': '艺', '劇': '剧', '樂': '乐', '書': '书', '畫': '画', '專': '专',
    '師': '师', '兒': '儿', '歲': '岁', '愛': '爱', '感': '感', '謝': '谢',
    '歡': '欢', '幫': '帮', '釋': '释', '簡': '简', '複': '复', '雜': '杂',
    '輕': '轻', '頭': '头', '轉': '转', '換': '换', '飛': '飞', '鐵': '铁',
    '橋': '桥', '臺': '台', '灣': '湾', '華': '华', '東': '东', '廣': '广',
    '後': '后', '週': '周', '禮': '礼', '幾': '几', '嗎': '吗', '囉': '啰',
  };

  static const List<String> _homophoneGroups = [
    '源缘元原园圆员援',
    '工功公攻宫弓',
    '音因阴殷',
    '蚁以已倚乙',
    '意亿议义易异亦疫艺忆',
    '生声升牲',
    '式事市世势视示适室',
    '期欺漆',
    '其奇齐旗骑',
    '机基积激鸡',
    '及级极即吉集急',
    '技计记继纪际',
    '制智治至致质置志',
    '布部步',
    '建健件舰',
    '间坚肩兼',
    '在再载',
    '他她它',
    '做作坐座',
    '新心欣辛',
    '形型行刑',
    '实十食石',
    '成程城承呈',
    '效校笑',
    '和合河核',
    '会惠汇绘',
    '利力例立历丽',
    '理里礼李',
    '提题',
    '与语宇雨',
    '于余鱼愚',
    '预育遇域',
    '言研严延盐',
    '权全泉',
    '中终钟',
    '经精晶',
    '保宝饱',
    '道到',
    '需须虚',
    '序续绪',
    '流留刘',
    '平评屏凭瓶',
    '直值职',
    '指纸',
    '像象向项',
    '互户护',
    '测策侧册',
    '分纷',
    '西息吸希',
    '系细',
    '结杰洁截捷',
    '将江',
    '奖讲',
    '副富复附负',
    '按案暗',
    '便变遍',
    '编边',
    '克刻客课',
    '运韵',
    '线现限',
    '先鲜',
    '显险',
    '界借届',
    '接阶',
    '版板',
    '办半伴',
    '换唤焕',
    '引隐',
    '领岭',
    '零龄',
    '另令',
    '服福',
    '数树',
    '术束',
  ];

  static final Map<String, int> _homophoneMap = () {
    final map = <String, int>{};
    for (var i = 0; i < _homophoneGroups.length; i++) {
      for (final rune in _homophoneGroups[i].runes) {
        final ch = String.fromCharCode(rune);
        map.putIfAbsent(ch, () => i);
      }
    }
    return map;
  }();

  static String toSimplified(String input) {
    final sb = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      sb.write(_tradToSimp[ch] ?? ch);
    }
    return sb.toString();
  }

  static String katakanaToHiragana(String input) {
    final sb = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x30A1 && rune <= 0x30F6) {
        sb.writeCharCode(rune - 0x60);
      } else if (rune >= 0xFF10 && rune <= 0xFF19) {
        sb.writeCharCode(rune - 0xFEE0);
      } else if (rune >= 0xFF21 && rune <= 0xFF3A) {
        sb.writeCharCode(rune - 0xFEE0);
      } else if (rune >= 0xFF41 && rune <= 0xFF5A) {
        sb.writeCharCode(rune - 0xFEE0);
      } else {
        sb.writeCharCode(rune);
      }
    }
    return sb.toString();
  }

  static String normalize(String input, {String lang = 'zh'}) {
    final base = lang == 'ja' ? katakanaToHiragana(input) : toSimplified(input);
    return base.toLowerCase().replaceAll(_ignorable, '').trim();
  }

  static bool isHomophone(String a, String b, {String lang = 'zh'}) {
    if (lang != 'zh') return false;
    if (a == b || !_cjk.hasMatch(a) || !_cjk.hasMatch(b)) return false;
    final ga = _homophoneMap[a];
    final gb = _homophoneMap[b];
    return ga != null && gb != null && ga == gb;
  }

  static final RegExp _enWordClean = RegExp(r"[^a-z0-9']");

  static String _normWord(String w) {
    return w.toLowerCase().replaceAll(_enWordClean, '');
  }

  static DiffReport _compareEnglishWords({
    required String title,
    required String body,
    required String transcript,
  }) {
    final titleWords = title.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final bodyWords = body.isNotEmpty
        ? body.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList()
        : <String>[];

    final refEntries = <({String raw, String norm, bool inBody})>[
      for (final w in titleWords) (raw: w, norm: _normWord(w), inBody: false),
      for (final w in bodyWords) (raw: w, norm: _normWord(w), inBody: true),
    ].where((e) => e.norm.isNotEmpty).toList();

    final hypEntries = transcript
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((w) => (raw: w, norm: _normWord(w)))
        .where((e) => e.norm.isNotEmpty)
        .toList();

    final n = refEntries.length;
    final m = hypEntries.length;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        if (refEntries[i].norm == hypEntries[j].norm) {
          dp[i][j] = dp[i + 1][j + 1] + 1;
        } else {
          dp[i][j] = dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1];
        }
      }
    }

    final rawOps = <({String type, int? ri, int? hi})>[];
    var i = 0;
    var j = 0;
    while (i < n && j < m) {
      if (refEntries[i].norm == hypEntries[j].norm) {
        rawOps.add((type: 'eq', ri: i, hi: j));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        rawOps.add((type: 'del', ri: i, hi: null));
        i++;
      } else {
        rawOps.add((type: 'ins', ri: null, hi: j));
        j++;
      }
    }
    while (i < n) {
      rawOps.add((type: 'del', ri: i++, hi: null));
    }
    while (j < m) {
      rawOps.add((type: 'ins', ri: null, hi: j++));
    }

    final ops = <({String type, int? ri, int? hi})>[];
    for (var k = 0; k < rawOps.length; k++) {
      final cur = rawOps[k];
      if (cur.type == 'del' && k + 1 < rawOps.length && rawOps[k + 1].type == 'ins') {
        ops.add((type: 'sub', ri: cur.ri, hi: rawOps[k + 1].hi));
        k++;
      } else if (cur.type == 'ins' && k + 1 < rawOps.length && rawOps[k + 1].type == 'del') {
        ops.add((type: 'sub', ri: rawOps[k + 1].ri, hi: cur.hi));
        k++;
      } else {
        ops.add(cur);
      }
    }

    final titleTokens = <DiffToken>[];
    final bodyTokens = <DiffToken>[];
    final issues = <DiffIssue>[];
    var okCount = 0;
    var subCount = 0;
    var delCount = 0;
    var insCount = 0;
    var lastInBody = false;

    void push(DiffToken tok, bool inBody) {
      final target = inBody ? bodyTokens : titleTokens;
      if (target.isNotEmpty) {
        target.add(const DiffToken(kind: DiffKind.ok, displayChar: ' '));
      }
      target.add(tok);
    }

    for (final op in ops) {
      if (op.type == 'ins') {
        insCount++;
        push(DiffToken(kind: DiffKind.ins, displayChar: hypEntries[op.hi!].raw), lastInBody);
        continue;
      }
      final ri = op.ri!;
      final refE = refEntries[ri];
      lastInBody = refE.inBody;
      if (op.type == 'eq') {
        okCount++;
        push(DiffToken(kind: DiffKind.ok, displayChar: refE.raw), refE.inBody);
      } else if (op.type == 'sub') {
        final hypW = hypEntries[op.hi!].raw;
        final start = (ri - 2).clamp(0, n);
        final end = (ri + 3).clamp(0, n);
        final snippet = refEntries.sublist(start, end).map((e) => e.raw).join(' ');
        final idx = issues.length;
        issues.add(DiffIssue(
          refChar: refE.raw,
          heardChar: hypW,
          section: refE.inBody ? 'Summary' : 'Lead sentence',
          contextSnippet: snippet,
        ));
        subCount++;
        push(DiffToken(kind: DiffKind.sub, displayChar: refE.raw, heardChar: hypW, issueIndex: idx), refE.inBody);
      } else {
        delCount++;
        push(DiffToken(kind: DiffKind.del, displayChar: refE.raw), refE.inBody);
      }
    }

    final pct = n == 0 ? 0 : ((okCount / n) * 100).round();
    return DiffReport(
      accuracyPct: pct,
      okCount: okCount,
      totalRefChars: n,
      subCount: subCount,
      delCount: delCount,
      insCount: insCount,
      homCount: 0,
      titleTokens: titleTokens,
      bodyTokens: bodyTokens,
      issues: issues,
      rawTranscript: transcript.trim(),
    );
  }

  static DiffReport compare({
    required String title,
    required String body,
    required String transcript,
    String lang = 'zh',
  }) {
    if (lang == 'en') {
      return _compareEnglishWords(title: title, body: body, transcript: transcript);
    }
    final combinedRef = body.isNotEmpty ? '$title\n$body' : title;
    final refClean = normalize(combinedRef, lang: lang);
    final hypClean = normalize(transcript, lang: lang);
    final a = refClean.runes.map(String.fromCharCode).toList();
    final b = hypClean.runes.map(String.fromCharCode).toList();

    final n = a.length;
    final m = b.length;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        if (a[i] == b[j]) {
          dp[i][j] = dp[i + 1][j + 1] + 1;
        } else {
          dp[i][j] = dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1];
        }
      }
    }

    final rawOps = <({String type, String? ref, String? hyp})>[];
    var i = 0;
    var j = 0;
    while (i < n && j < m) {
      if (a[i] == b[j]) {
        rawOps.add((type: 'eq', ref: a[i], hyp: b[j]));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        rawOps.add((type: 'del', ref: a[i], hyp: null));
        i++;
      } else {
        rawOps.add((type: 'ins', ref: null, hyp: b[j]));
        j++;
      }
    }
    while (i < n) {
      rawOps.add((type: 'del', ref: a[i++], hyp: null));
    }
    while (j < m) {
      rawOps.add((type: 'ins', ref: null, hyp: b[j++]));
    }

    final ops = <({String type, String? ref, String? hyp})>[];
    for (var k = 0; k < rawOps.length; k++) {
      final cur = rawOps[k];
      if (cur.type == 'del' && k + 1 < rawOps.length && rawOps[k + 1].type == 'ins') {
        ops.add((type: 'sub', ref: cur.ref, hyp: rawOps[k + 1].hyp));
        k++;
      } else if (cur.type == 'ins' && k + 1 < rawOps.length && rawOps[k + 1].type == 'del') {
        ops.add((type: 'sub', ref: rawOps[k + 1].ref, hyp: cur.hyp));
        k++;
      } else {
        ops.add(cur);
      }
    }

    final refRawChars = combinedRef.runes.map(String.fromCharCode).toList();
    final titleTokens = <DiffToken>[];
    final bodyTokens = <DiffToken>[];
    final issues = <DiffIssue>[];
    var inBody = false;
    var rawCursor = 0;
    var okCount = 0;
    var subCount = 0;
    var delCount = 0;
    var insCount = 0;
    var homCount = 0;

    void push(DiffToken token) {
      if (inBody) {
        bodyTokens.add(token);
      } else {
        titleTokens.add(token);
      }
    }

    void flushPunct() {
      while (rawCursor < refRawChars.length && _ignorable.hasMatch(refRawChars[rawCursor])) {
        final ch = refRawChars[rawCursor++];
        if (ch == '\n') {
          inBody = true;
        } else {
          push(DiffToken(kind: DiffKind.ok, displayChar: ch));
        }
      }
    }

    for (final op in ops) {
      if (op.type == 'ins') {
        insCount++;
        push(DiffToken(kind: DiffKind.ins, displayChar: op.hyp ?? ''));
        continue;
      }
      flushPunct();
      final idx = rawCursor;
      final display = rawCursor < refRawChars.length ? refRawChars[rawCursor++] : (op.ref ?? '');
      if (op.type == 'eq') {
        okCount++;
        push(DiffToken(kind: DiffKind.ok, displayChar: display));
      } else if (op.type == 'sub') {
        final refC = op.ref ?? '';
        final hypC = op.hyp ?? '';
        if (isHomophone(refC, hypC, lang: lang)) {
          okCount++;
          homCount++;
          push(DiffToken(kind: DiffKind.homophone, displayChar: display, heardChar: hypC));
        } else {
          final start = (idx - 5).clamp(0, refRawChars.length);
          final end = (idx + 6).clamp(0, refRawChars.length);
          final snippet = refRawChars.sublist(start, end).join().replaceAll('\n', ' ');
          final issueIdx = issues.length;
          issues.add(DiffIssue(
            refChar: display,
            heardChar: hypC,
            section: inBody ? '正文总结' : '题目句',
            contextSnippet: snippet,
          ));
          subCount++;
          push(DiffToken(
            kind: DiffKind.sub,
            displayChar: display,
            heardChar: hypC,
            issueIndex: issueIdx,
          ));
        }
      } else if (op.type == 'del') {
        delCount++;
        push(DiffToken(kind: DiffKind.del, displayChar: display));
      }
    }
    flushPunct();

    final pct = n == 0 ? 0 : ((okCount / n) * 100).round();
    return DiffReport(
      accuracyPct: pct,
      okCount: okCount,
      totalRefChars: n,
      subCount: subCount,
      delCount: delCount,
      insCount: insCount,
      homCount: homCount,
      titleTokens: titleTokens,
      bodyTokens: bodyTokens,
      issues: issues,
      rawTranscript: lang == 'ja' ? transcript.trim() : toSimplified(transcript.trim()),
    );
  }
}
