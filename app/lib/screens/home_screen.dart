import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/news_models.dart';
import '../services/asr_service.dart';
import '../services/diff_service.dart';
import '../services/digest_service.dart';

class _CharSpan {
  const _CharSpan({
    required this.text,
    required this.startSec,
    required this.endSec,
  });

  final String text;
  final double startSec;
  final double endSec;
}

class _LocalRecording {
  const _LocalRecording({
    required this.path,
    required this.durationSec,
  });

  final String path;
  final double durationSec;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final DigestService _digestService = DigestService();
  final AsrService _asrService = AsrService();
  final AudioPlayer _ttsPlayer = AudioPlayer();
  final AudioPlayer _recPlayer = AudioPlayer();
  final AudioRecorder _recorder = AudioRecorder();
  static const MethodChannel _macRecChannel = MethodChannel('daily_news_tutor/recorder');
  final PageController _pageController = PageController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  String _lang = 'zh';
  NewsDigest? _digest;
  bool _loading = true;
  String? _error;
  int _currentIndex = 0;

  // TTS playback state
  String? _activeTtsDomain;
  String? _activeTtsMode; // 'normal' | 'slow' | 'summary'
  String? _loadingTtsDomain;
  String? _loadingTtsMode;
  Duration _ttsPosition = Duration.zero;
  final Map<String, DomainTimings?> _timingsCache = {};
  final Map<String, String> _audioPathCache = {};
  final Map<String, Future<String?>> _audioDownloadFutures = {};
  final Set<String> _prefetchingAudioKeys = {};
  double? _pendingSeekSec;

  // Local recording state (Native AVAudioEngine on macOS, PCM stream elsewhere)
  final Map<String, _LocalRecording> _recordings = {};
  bool _isRecording = false;
  bool _isStoppingRec = false;
  String? _recordingDomainKey;
  String? _recordingOutPath;
  DateTime? _recordingStartTime;
  Timer? _recTimer;
  double _recElapsedSec = 0;
  StreamSubscription<Uint8List>? _pcmSub;
  final BytesBuilder _pcmBuffer = BytesBuilder(copy: false);
  final List<double> _waveLevels = List<double>.filled(16, 0.12);
  String? _activeRecPlayDomain;
  final Map<String, String> _recStatusMap = {};

  // Debug drawer state
  DebugRawDigest? _debugData;
  bool _debugLoading = false;
  String? _debugError;

  StreamSubscription<Duration>? _ttsPosSub;
  StreamSubscription<void>? _ttsDoneSub;
  StreamSubscription<void>? _recDoneSub;

  @override
  void initState() {
    super.initState();
    _macRecChannel.setMethodCallHandler((call) async {
      if (call.method == 'onLevel' && _isRecording && mounted) {
        final raw = (call.arguments as num?)?.toDouble() ?? 0.0;
        // Boost typical MacBook mic levels (often 0.02-0.25 after rms*5.2) with a square-root curve
        final boosted = math.pow((raw * 3.2).clamp(0.0, 1.0), 0.52).toDouble();
        final normalized = boosted.clamp(0.10, 1.0);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        setState(() {
          for (var i = 0; i < _waveLevels.length; i++) {
            final mid = (_waveLevels.length - 1) / 2.0;
            final dist = (i - mid).abs() / mid;
            final wave = 0.62 + 0.38 * math.sin(nowMs / 95.0 + i * 0.85);
            final target = (normalized * (1.0 - dist * 0.35) * wave).clamp(0.10, 1.0);
            _waveLevels[i] = _waveLevels[i] * 0.32 + target * 0.68;
          }
        });
      }
    });
    _ttsPosSub = _ttsPlayer.onPositionChanged.listen((pos) {
      if (!mounted || _activeTtsDomain == null) return;
      setState(() => _ttsPosition = pos);
    });
    _ttsDoneSub = _ttsPlayer.onPlayerComplete.listen((_) {
      if (!mounted) return;
      _stopTts();
    });
    _recDoneSub = _recPlayer.onPlayerComplete.listen((_) {
      if (!mounted) return;
      _stopRecReplay();
    });
    _loadDigest();
  }

  @override
  void dispose() {
    _ttsPosSub?.cancel();
    _ttsDoneSub?.cancel();
    _recDoneSub?.cancel();
    _pcmSub?.cancel();
    _recTimer?.cancel();
    _ttsPlayer.dispose();
    _recPlayer.dispose();
    _recorder.dispose();
    _pageController.dispose();
    super.dispose();
  }

  String? get _activeDomainKey {
    final keys = _digest?.domainKeys;
    if (keys == null || keys.isEmpty || _currentIndex >= keys.length) {
      return null;
    }
    return keys[_currentIndex];
  }

  Future<void> _loadDigest() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _stopTts();
    await _stopRecording();
    await _stopRecReplay();
    try {
      final requestedLang = _lang;
      final digest = await _digestService.fetchLatestDigest(lang: requestedLang);
      if (!mounted || requestedLang != _lang) return;
      setState(() {
        _digest = digest;
        _loading = false;
        _currentIndex = 0;
        _timingsCache.clear();
      });
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
      unawaited(_prefetchDigestAudio(digest, requestedLang));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _loadDebugRaw() async {
    setState(() {
      _debugLoading = true;
      _debugError = null;
    });
    try {
      final data = await _digestService.fetchDebugRaw(lang: _lang);
      if (!mounted) return;
      setState(() {
        _debugData = data;
        _debugLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _debugLoading = false;
        _debugError = e.toString();
      });
    }
  }

  Future<DomainTimings?> _ensureTimings(DomainItem item) async {
    if (_timingsCache.containsKey(item.domainKey)) {
      return _timingsCache[item.domainKey];
    }
    final path = item.audio?.timingsUrl;
    if (path == null) {
      _timingsCache[item.domainKey] = null;
      return null;
    }
    final timings = await _digestService.fetchTimings(path, lang: _lang);
    _timingsCache[item.domainKey] = timings;
    return timings;
  }

  double? _findSummaryStartSec(DomainItem item, DomainTimings? timings) {
    if (timings == null || timings.normalEvents.isEmpty) return null;
    final events = timings.normalEvents;
    var pos = 0;
    var idx = 0;
    while (idx < events.length) {
      final tok = events[idx].text.trim();
      if (tok.isEmpty) {
        idx++;
        continue;
      }
      final found = item.sentence.indexOf(tok, pos);
      if (found == -1) break;
      pos = found + tok.length;
      idx++;
    }
    if (idx < events.length) {
      return events[idx].t;
    }
    return null;
  }

  String _audioCacheKey(String lang, String date, String domainKey) => '$lang|$date|$domainKey';

  Future<String?> _ensureAudioLocal(
    DomainItem item, {
    required String lang,
    required String date,
  }) async {
    final relPath = item.audio?.audioUrl;
    if (relPath == null || relPath.isEmpty) return null;

    final cacheKey = _audioCacheKey(lang, date, item.domainKey);
    final cached = _audioPathCache[cacheKey];
    if (cached != null && await File(cached).exists()) {
      return cached;
    }

    final existing = _audioDownloadFutures[cacheKey];
    if (existing != null) {
      return existing;
    }

    final future = () async {
      if (mounted) {
        setState(() => _prefetchingAudioKeys.add(cacheKey));
      }
      try {
        final dir = await getTemporaryDirectory();
        final safeDate = date.replaceAll(RegExp(r'[^0-9A-Za-z_-]'), '_');
        final targetPath = '${dir.path}/dnt_tts_${lang}_${safeDate}_${item.domainKey}.mp3';
        final targetFile = File(targetPath);
        if (await targetFile.exists() && await targetFile.length() > 1024) {
          _audioPathCache[cacheKey] = targetPath;
          return targetPath;
        }
        final downloaded = await _digestService.downloadAudioFile(
          relPath,
          targetPath: targetPath,
          lang: lang,
        );
        _audioPathCache[cacheKey] = downloaded.path;
        return downloaded.path;
      } catch (_) {
        return null;
      } finally {
        _audioDownloadFutures.remove(cacheKey);
        if (mounted) {
          setState(() => _prefetchingAudioKeys.remove(cacheKey));
        }
      }
    }();

    _audioDownloadFutures[cacheKey] = future;
    return future;
  }

  Future<void> _prefetchDigestAudio(NewsDigest digest, String lang) async {
    final keys = digest.domainKeys;
    if (keys.isEmpty) return;

    // 优先预下载当前第一条新闻的音频与时间轴
    final first = digest.itemsByDomain[keys.first];
    if (first != null && first.audio != null && first.audio!.isReady) {
      await Future.wait([
        _ensureAudioLocal(first, lang: lang, date: digest.date),
        _ensureTimings(first),
      ]);
    }
    if (!mounted || lang != _lang || _digest?.date != digest.date) return;

    // 其余领域在后台继续并行预下载，滑过去即可秒播
    final rest = <Future<void>>[];
    for (var i = 1; i < keys.length; i++) {
      final item = digest.itemsByDomain[keys[i]];
      if (item == null || item.audio == null || !item.audio!.isReady) continue;
      rest.add(_ensureAudioLocal(item, lang: lang, date: digest.date).then((_) {}));
      rest.add(_ensureTimings(item).then((_) {}));
    }
    await Future.wait(rest);
  }

  Future<void> _stopTts() async {
    await _ttsPlayer.stop();
    if (!mounted) return;
    setState(() {
      _activeTtsDomain = null;
      _activeTtsMode = null;
      _loadingTtsDomain = null;
      _loadingTtsMode = null;
      _ttsPosition = Duration.zero;
      _pendingSeekSec = null;
    });
  }

  Future<void> _playTts(DomainItem item, String mode) async {
    final isSame = (_activeTtsDomain == item.domainKey && _activeTtsMode == mode) ||
        (_loadingTtsDomain == item.domainKey && _loadingTtsMode == mode);
    await _stopRecording();
    await _stopRecReplay();
    await _stopTts();
    if (isSame) return;

    final audioPath = item.audio?.audioUrl;
    final digest = _digest;
    if (audioPath == null || digest == null) return;

    final lang = _lang;
    final date = digest.date;
    final cacheKey = _audioCacheKey(lang, date, item.domainKey);
    final hasCachedFile = _audioPathCache[cacheKey] != null && File(_audioPathCache[cacheKey]!).existsSync();

    if (!hasCachedFile) {
      setState(() {
        _loadingTtsDomain = item.domainKey;
        _loadingTtsMode = mode;
      });
    } else {
      setState(() {
        _activeTtsDomain = item.domainKey;
        _activeTtsMode = mode;
        _ttsPosition = Duration.zero;
      });
    }

    final results = await Future.wait<dynamic>([
      _ensureAudioLocal(item, lang: lang, date: date),
      _ensureTimings(item),
    ]);
    final localPath = results[0] as String?;
    final timings = results[1] as DomainTimings?;

    if (!mounted) return;
    final stillRequested = (_loadingTtsDomain == item.domainKey && _loadingTtsMode == mode) ||
        (_activeTtsDomain == item.domainKey && _activeTtsMode == mode);
    if (!stillRequested || lang != _lang) return;

    setState(() {
      _loadingTtsDomain = null;
      _loadingTtsMode = null;
      _activeTtsDomain = item.domainKey;
      _activeTtsMode = mode;
      _ttsPosition = Duration.zero;
    });

    _pendingSeekSec = mode == 'summary' ? _findSummaryStartSec(item, timings) : null;

    try {
      await _ttsPlayer.setPlaybackRate(mode == 'slow' ? 0.75 : 1.0);
      if (localPath != null) {
        await _ttsPlayer.play(DeviceFileSource(localPath));
      } else {
        // 下载失败时回退到流式播放
        await _ttsPlayer.play(UrlSource(DigestService.buildDataUrl(audioPath, lang: lang)));
      }
      if (_pendingSeekSec != null && _pendingSeekSec! > 0) {
        await _ttsPlayer.seek(
          Duration(milliseconds: (_pendingSeekSec! * 1000).round()),
        );
        _pendingSeekSec = null;
      }
    } catch (e) {
      await _stopTts();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('暂无法播放音频：$e')),
      );
    }
  }

  Future<void> _stopRecReplay() async {
    await _recPlayer.stop();
    if (!mounted) return;
    setState(() => _activeRecPlayDomain = null);
  }

  Future<void> _toggleRecReplay(String domainKey) async {
    final rec = _recordings[domainKey];
    if (rec == null) return;
    final isSame = _activeRecPlayDomain == domainKey;
    await _stopTts();
    await _stopRecording();
    await _stopRecReplay();
    if (isSame) return;

    setState(() => _activeRecPlayDomain = domainKey);
    try {
      await _recPlayer.setPlaybackRate(1.0);
      await _recPlayer.play(DeviceFileSource(rec.path));
    } catch (e) {
      await _stopRecReplay();
      if (!mounted) return;
      setState(() => _recStatusMap[domainKey] = '回放失败：$e');
    }
  }

  Future<void> _toggleRecording(String domainKey) async {
    if (_isRecording && _recordingDomainKey == domainKey) {
      await _stopRecording();
      return;
    }
    await _stopTts();
    await _stopRecReplay();
    await _stopRecording();

    final dir = await getTemporaryDirectory();
    final outPath = '${dir.path}/dnt_rec_${domainKey}_${DateTime.now().millisecondsSinceEpoch}.wav';

    if (Platform.isMacOS || Platform.isIOS) {
      bool granted = false;
      try {
        granted = await _macRecChannel.invokeMethod<bool>('hasPermission') ?? false;
      } catch (e) {
        if (!mounted) return;
        setState(() => _recStatusMap[domainKey] = '权限检查失败：$e');
        return;
      }
      if (!granted) {
        if (!mounted) return;
        setState(() => _recStatusMap[domainKey] = '未获得麦克风权限，请在系统设置 → 隐私与安全性 → 麦克风 中开启 daily_news_tutor。');
        return;
      }
      try {
        await _macRecChannel.invokeMethod<bool>('start', {'path': outPath});
      } catch (e) {
        if (!mounted) return;
        setState(() => _recStatusMap[domainKey] = '无法开始录音：$e');
        return;
      }
      _recordingStartTime = DateTime.now();
      _recordingOutPath = outPath;
      _isRecording = true;
      _isStoppingRec = false;
      _recordingDomainKey = domainKey;
      _recElapsedSec = 0;
      _recTimer?.cancel();
      _recTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || !_isRecording || _recordingStartTime == null) return;
        setState(() {
          _recElapsedSec = DateTime.now().difference(_recordingStartTime!).inMilliseconds / 1000.0;
        });
      });
      setState(() => _recStatusMap[domainKey] = '录音中（16kHz 单声道 · 纯本地）…');
      return;
    }

    final hasPerm = await _recorder.hasPermission();
    if (!hasPerm) {
      if (!mounted) return;
      setState(() {
        _recStatusMap[domainKey] = '未获得麦克风权限，请在系统设置中允许访问。';
      });
      return;
    }

    Stream<Uint8List> stream;
    try {
      stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recStatusMap[domainKey] = '无法开始录音：$e';
      });
      return;
    }

    _pcmBuffer.clear();
    _recordingStartTime = DateTime.now();
    _recordingOutPath = outPath;
    _isRecording = true;
    _isStoppingRec = false;
    _recordingDomainKey = domainKey;
    _recElapsedSec = 0;

    _recTimer?.cancel();
    _recTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted || !_isRecording || _recordingStartTime == null) return;
      setState(() {
        _recElapsedSec = DateTime.now().difference(_recordingStartTime!).inMilliseconds / 1000.0;
      });
    });

    final prevSub = _pcmSub;
    _pcmSub = null;
    prevSub?.cancel();
    var lastWaveMs = 0;
    _pcmSub = stream.listen(
      (chunk) {
        if (!_isRecording || chunk.isEmpty) return;
        _pcmBuffer.add(chunk);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (!mounted || nowMs - lastWaveMs < 75) return;
        lastWaveMs = nowMs;

        final sampleCount = chunk.length ~/ 2;
        if (sampleCount == 0) return;
        final bd = ByteData.sublistView(chunk);
        var sumSq = 0.0;
        final step = math.max(1, sampleCount ~/ 128);
        var counted = 0;
        for (var i = 0; i < sampleCount; i += step) {
          final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
          sumSq += s * s;
          counted++;
        }
        final rms = math.sqrt(sumSq / math.max(1, counted));
        final normalized = (rms * 5.2).clamp(0.08, 1.0);
        setState(() {
          for (var i = 0; i < _waveLevels.length; i++) {
            final mid = (_waveLevels.length - 1) / 2.0;
            final dist = (i - mid).abs() / mid;
            final jitter = 0.72 + (math.sin(nowMs / 120 + i) * 0.28);
            final target = (normalized * (1.0 - dist * 0.42) * jitter).clamp(0.08, 1.0);
            _waveLevels[i] = _waveLevels[i] * 0.45 + target * 0.55;
          }
        });
      },
      onError: (Object err) {
        if (!mounted) return;
        setState(() {
          _recStatusMap[domainKey] = '录音流错误：$err';
        });
      },
    );

    setState(() {
      _recStatusMap[domainKey] = '录音中（16kHz 单声道 · 纯本地）…';
    });
  }

  void _writeWavFile(String path, Uint8List pcmBytes, int sampleRate, int channels) {
    final dataLen = pcmBytes.length;
    final byteRate = sampleRate * channels * 2;
    final blockAlign = channels * 2;
    final header = ByteData(44);
    header.setUint8(0, 0x52);
    header.setUint8(1, 0x49);
    header.setUint8(2, 0x46);
    header.setUint8(3, 0x46);
    header.setUint32(4, 36 + dataLen, Endian.little);
    header.setUint8(8, 0x57);
    header.setUint8(9, 0x41);
    header.setUint8(10, 0x56);
    header.setUint8(11, 0x45);
    header.setUint8(12, 0x66);
    header.setUint8(13, 0x6d);
    header.setUint8(14, 0x74);
    header.setUint8(15, 0x20);
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, 16, Endian.little);
    header.setUint8(36, 0x64);
    header.setUint8(37, 0x61);
    header.setUint8(38, 0x74);
    header.setUint8(39, 0x61);
    header.setUint32(40, dataLen, Endian.little);

    final builder = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(pcmBytes);
    File(path).writeAsBytesSync(builder.takeBytes(), flush: true);
  }

  Future<void> _stopRecording() async {
    if (!_isRecording || _isStoppingRec) return;
    _isStoppingRec = true;
    final key = _recordingDomainKey;
    final outPath = _recordingOutPath;
    final elapsedFallback = _recordingStartTime == null
        ? _recElapsedSec
        : math.max(0.1, DateTime.now().difference(_recordingStartTime!).inMilliseconds / 1000.0);

    _recTimer?.cancel();
    _recTimer = null;
    final pcmSub = _pcmSub;
    _pcmSub = null;
    pcmSub?.cancel();

    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordingDomainKey = null;
        _recordingOutPath = null;
        _recordingStartTime = null;
        for (var i = 0; i < _waveLevels.length; i++) {
          _waveLevels[i] = 0.12;
        }
      });
    }

    if (Platform.isMacOS || Platform.isIOS) {
      try {
        final res = await _macRecChannel.invokeMapMethod<String, dynamic>('stop');
        final path = (res?['path'] as String?) ?? outPath;
        final bytes = (res?['bytes'] as num?)?.toInt() ?? 0;
        final dur = (res?['durationSec'] as num?)?.toDouble() ?? elapsedFallback;
        _isStoppingRec = false;
        if (!mounted || key == null) return;
        setState(() {
          if (path != null && path.isNotEmpty && bytes > 320) {
            final old = _recordings[key];
            if (old != null && old.path != path) {
              try {
                File(old.path).deleteSync();
              } catch (_) {}
            }
            _recordings[key] = _LocalRecording(path: path, durationSec: dur);
            _recStatusMap[key] = '已录制 ${_formatDuration(dur)} · 可回放或逐字纠错';
          } else {
            _recStatusMap[key] = '未录到有效声音（收到 $bytes 字节），请检查系统麦克风输入。';
          }
        });
      } catch (e) {
        _isStoppingRec = false;
        if (!mounted || key == null) return;
        setState(() => _recStatusMap[key] = '停止录音失败：$e');
      }
      return;
    }

    final pcmBytes = _pcmBuffer.takeBytes();
    try {
      await _recorder.stop().timeout(const Duration(seconds: 2));
    } catch (_) {}

    var savedOk = false;
    double durationSec = elapsedFallback;
    if (key != null && outPath != null && pcmBytes.length > 320) {
      try {
        _writeWavFile(outPath, pcmBytes, 16000, 1);
        durationSec = math.max(0.1, pcmBytes.length / (16000 * 2));
        savedOk = true;
      } catch (_) {
        savedOk = false;
      }
    }

    _isStoppingRec = false;
    if (!mounted || key == null) return;
    setState(() {
      if (savedOk && outPath != null) {
        final old = _recordings[key];
        if (old != null && old.path != outPath) {
          try {
            File(old.path).deleteSync();
          } catch (_) {}
        }
        _recordings[key] = _LocalRecording(path: outPath, durationSec: durationSec);
        _recStatusMap[key] = '已录制 ${_formatDuration(durationSec)} · 可回放或逐字纠错';
      } else {
        _recStatusMap[key] = '未录到有效声音（收到 ${pcmBytes.length} 字节），请重试。';
      }
    });
  }

  void _clearRecording(String domainKey) {
    if (_activeRecPlayDomain == domainKey) _stopRecReplay();
    final old = _recordings.remove(domainKey);
    if (old != null) {
      try {
        File(old.path).deleteSync();
      } catch (_) {}
    }
    setState(() {
      _recStatusMap.remove(domainKey);
    });
  }

  void _goToPage(int index) {
    final keys = _digest?.domainKeys;
    if (keys == null || keys.isEmpty) return;
    final clamped = index.clamp(0, keys.length - 1);
    if (clamped == _currentIndex) return;
    _pageController.animateToPage(
      clamped,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _onPageChanged(int index) {
    if (index == _currentIndex) return;
    _stopTts();
    _stopRecording();
    _stopRecReplay();
    setState(() => _currentIndex = index);
  }

  String _formatDuration(double sec) {
    final s = math.max(0, sec.floor());
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  void _showAsrModal(DomainItem item) {
    final rec = _recordings[item.domainKey];
    if (rec == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => _AsrModalDialog(
        item: item,
        wavPath: rec.path,
        asrService: _asrService,
        lang: _lang,
      ),
    );
  }

  List<_CharSpan> _buildSpans(String text, List<AudioTimingEvent> events, int startIdx) {
    final spans = <_CharSpan>[];
    var pos = 0;
    var idx = startIdx;
    while (idx < events.length) {
      final ev = events[idx];
      final tok = ev.text.trim();
      if (tok.isEmpty) {
        idx++;
        continue;
      }
      final found = text.indexOf(tok, pos);
      if (found == -1) break;
      if (found > pos) {
        spans.add(_CharSpan(text: text.substring(pos, found), startSec: -1, endSec: -1));
      }
      spans.add(_CharSpan(
        text: tok,
        startSec: ev.t,
        endSec: ev.t + math.max(0.08, ev.d),
      ));
      pos = found + tok.length;
      idx++;
    }
    if (pos < text.length) {
      spans.add(_CharSpan(text: text.substring(pos), startSec: -1, endSec: -1));
    }
    return spans;
  }

  Widget _buildHighlightedText({
    required String text,
    required TextStyle style,
    required List<_CharSpan>? spans,
    required bool isPlayingHere,
  }) {
    if (spans == null || spans.isEmpty || !isPlayingHere) {
      return RichText(text: TextSpan(text: text, style: style));
    }
    final curSec = _ttsPosition.inMilliseconds / 1000.0;
    final cs = Theme.of(context).colorScheme;
    return RichText(
      text: TextSpan(
        style: style,
        children: spans.map((s) {
          final active = s.startSec >= 0 && curSec >= s.startSec && curSec <= s.endSec + 0.08;
          return TextSpan(
            text: s.text,
            style: active
                ? style.copyWith(
                    backgroundColor: cs.primary.withValues(alpha: 0.22),
                    decoration: TextDecoration.underline,
                    decorationColor: cs.primary,
                    decorationThickness: 2,
                  )
                : style,
          );
        }).toList(),
      ),
    );
  }

  Widget _buildCard(DomainItem? item, String domainKey) {
    final cs = Theme.of(context).colorScheme;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final label = domainLabelFor(domainKey, _lang);
    if (item == null) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        padding: EdgeInsets.all(isCompact ? 18 : 24),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildBadge(label),
            const SizedBox(height: 28),
            Center(
              child: Text(
                '今日暂无该领域入选新闻。',
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    }

    final timings = _timingsCache[item.domainKey];
    final isPlayingDomain = _activeTtsDomain == item.domainKey;
    List<_CharSpan>? sentenceSpans;
    List<_CharSpan>? summarySpans;
    if (isPlayingDomain && timings != null && timings.normalEvents.isNotEmpty) {
      final events = timings.normalEvents;
      if (_activeTtsMode != 'summary') {
        sentenceSpans = _buildSpans(item.sentence, events, 0);
      }
      var nextIdx = 0;
      var pos = 0;
      while (nextIdx < events.length) {
        final tok = events[nextIdx].text.trim();
        if (tok.isEmpty) {
          nextIdx++;
          continue;
        }
        final found = item.sentence.indexOf(tok, pos);
        if (found == -1) break;
        pos = found + tok.length;
        nextIdx++;
      }
      summarySpans = _buildSpans(item.summary, events, nextIdx);
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(isCompact ? 0 : 4, 4, isCompact ? 0 : 4, isCompact ? 148 : 108),
      child: Container(
        padding: EdgeInsets.all(isCompact ? 16 : 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: cs.primary.withValues(alpha: 0.28)),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.28],
            colors: [
              cs.primaryContainer.withValues(alpha: 0.35),
              cs.surface,
            ],
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildBadge(item.headline.isNotEmpty && item.headline != item.sentence ? '${domainLabelFor(item.domainKey, _lang)} · ${item.headline}' : domainLabelFor(item.domainKey, _lang)),
            SizedBox(height: isCompact ? 10 : 14),
            _buildHighlightedText(
              text: item.sentence,
              style: TextStyle(
                fontSize: isCompact ? 19 : 22,
                fontWeight: FontWeight.w700,
                height: isCompact ? 1.45 : 1.5,
                color: cs.onSurface,
              ),
              spans: sentenceSpans,
              isPlayingHere: isPlayingDomain && _activeTtsMode != 'summary',
            ),
            SizedBox(height: isCompact ? 10 : 14),
            _buildAudioBar(item),
            if (item.summary.isNotEmpty) ...[
              SizedBox(height: isCompact ? 10 : 14),
              _buildHighlightedText(
                text: item.summary,
                style: TextStyle(
                  fontSize: isCompact ? 15.5 : 16,
                  height: isCompact ? 1.7 : 1.85,
                  color: cs.onSurface,
                ),
                spans: summarySpans,
                isPlayingHere: isPlayingDomain,
              ),
            ],
            if (item.coachTip != null) ...[
              const SizedBox(height: 18),
              Divider(color: cs.outlineVariant, height: 1),
              const SizedBox(height: 12),
              RichText(
                text: TextSpan(
                  style: TextStyle(fontSize: 13.5, color: cs.onSurface, height: 1.6),
                  children: [
                    const TextSpan(
                      text: '发音提醒：',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextSpan(text: item.coachTip!),
                  ],
                ),
              ),
            ],
            if (item.sources.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: item.sources.map((s) {
                  return InkWell(
                    onTap: () => launchUrl(Uri.parse(s.url)),
                    child: Text(
                      '来源：${s.name} ↗',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurfaceVariant,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBadge(String text) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: cs.primary,
        ),
      ),
    );
  }

  Widget _buildAudioBar(DomainItem item) {
    final cs = Theme.of(context).colorScheme;
    if (item.audio == null || !item.audio!.isReady) {
      return Text(
        '（暂无可用音频）',
        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
      );
    }

    final digest = _digest;
    final cacheKey = digest == null ? null : _audioCacheKey(_lang, digest.date, item.domainKey);
    final isPrefetchingHere = cacheKey != null &&
        _prefetchingAudioKeys.contains(cacheKey) &&
        _loadingTtsDomain != item.domainKey;

    Widget buildLabel(String text, {required bool loading, required Color color}) {
      if (!loading) {
        return Text(text, style: const TextStyle(fontSize: 13));
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
          const SizedBox(width: 6),
          const Text('下载中…', style: TextStyle(fontSize: 13)),
        ],
      );
    }

    Widget btn(String mode, String label, {bool primary = false}) {
      final active = _activeTtsDomain == item.domainKey && _activeTtsMode == mode;
      final loading = _loadingTtsDomain == item.domainKey && _loadingTtsMode == mode;
      final text = active ? '⏹ 停止' : label;
      if (primary) {
        final fg = (active || loading) ? cs.primary : cs.onPrimary;
        return FilledButton(
          onPressed: () => _playTts(item, mode),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            backgroundColor: (active || loading) ? cs.primaryContainer : cs.primary,
            foregroundColor: fg,
          ),
          child: buildLabel(text, loading: loading, color: fg),
        );
      }
      final fg = (active || loading) ? cs.primary : cs.onSurface;
      return OutlinedButton(
        onPressed: () => _playTts(item, mode),
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          side: BorderSide(color: (active || loading) ? cs.primary : cs.outlineVariant),
          backgroundColor: (active || loading) ? cs.primaryContainer.withValues(alpha: 0.5) : null,
          foregroundColor: fg,
        ),
        child: buildLabel(text, loading: loading, color: fg),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        btn('normal', '▶ 朗读全文', primary: true),
        btn('slow', '🐢 慢速朗读'),
        btn('summary', '🔊 仅读总结'),
        if (isPrefetchingHere)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  valueColor: AlwaysStoppedAnimation<Color>(cs.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '正在下载音频…',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildRecDock() {
    final key = _activeDomainKey;
    final item = key == null ? null : _digest?.itemsByDomain[key];
    if (key == null || item == null) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final rec = _recordings[key];
    final isRecHere = _isRecording && _recordingDomainKey == key;
    final isPlayHere = _activeRecPlayDomain == key;
    final timerText = isRecHere
        ? _formatDuration(_recElapsedSec)
        : (rec != null ? _formatDuration(rec.durationSec) : '00:00');
    final statusText = _recStatusMap[key] ?? '';
    final statusHasTime = statusText.startsWith('已录制 ');

    final waveWidget = Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _waveLevels
            .map((lv) => AnimatedContainer(
                  duration: const Duration(milliseconds: 65),
                  curve: Curves.easeOut,
                  width: 3,
                  height: 4 + lv * 14,
                  margin: const EdgeInsets.symmetric(horizontal: 1.1),
                  decoration: BoxDecoration(
                    color: Colors.red,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ))
            .toList(),
      ),
    );

    final recBtn = OutlinedButton(
      onPressed: () => _toggleRecording(key),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 14, vertical: 8),
        side: BorderSide(color: isRecHere ? Colors.red : cs.outlineVariant),
        backgroundColor: isRecHere ? Colors.red.withValues(alpha: 0.12) : null,
        foregroundColor: isRecHere ? Colors.red : cs.onSurface,
      ),
      child: Text(
        isRecHere ? '⏹ 停止' : '● 录音跟读',
        style: TextStyle(fontSize: isCompact ? 12.5 : 13),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    final playBtn = OutlinedButton(
      onPressed: rec == null ? null : () => _toggleRecReplay(key),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 14, vertical: 8),
        side: BorderSide(color: isPlayHere ? cs.primary : cs.outlineVariant),
        backgroundColor: isPlayHere ? cs.primaryContainer.withValues(alpha: 0.45) : null,
        foregroundColor: isPlayHere ? cs.primary : cs.onSurface,
      ),
      child: Text(
        isPlayHere ? '⏹ 停止' : '▶ 回放录音',
        style: TextStyle(fontSize: isCompact ? 12.5 : 13),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    final asrBtn = FilledButton(
      onPressed: rec == null ? null : () => _showAsrModal(item),
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 14, vertical: 8),
      ),
      child: Text(
        '🔍 逐字纠错',
        style: TextStyle(fontSize: isCompact ? 12.5 : 13),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(top: BorderSide(color: cs.outlineVariant)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 14,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      padding: EdgeInsets.symmetric(horizontal: isCompact ? 14 : 16, vertical: isCompact ? 8 : 10),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: isCompact
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(child: recBtn),
                          const SizedBox(width: 8),
                          Expanded(child: playBtn),
                          const SizedBox(width: 8),
                          Expanded(child: asrBtn),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (isRecHere) ...[
                            waveWidget,
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              isRecHere
                                  ? '$timerText · 录音中（纯本地）'
                                  : (statusText.isNotEmpty
                                      ? statusText
                                      : '仅本地处理，不上传'),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (rec != null && !isRecHere) ...[
                            const SizedBox(width: 4),
                            TextButton(
                              onPressed: () => _clearRecording(key),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text('清除', style: TextStyle(fontSize: 11.5)),
                            ),
                          ],
                        ],
                      ),
                    ],
                  )
                : Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      recBtn,
                      playBtn,
                      asrBtn,
                      TextButton(
                        onPressed: rec == null ? null : () => _clearRecording(key),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        child: const Text('🗑 清除', style: TextStyle(fontSize: 13)),
                      ),
                      if (isRecHere) waveWidget,
                      if (isRecHere || !statusHasTime)
                        Text(
                          timerText,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      if (statusText.isNotEmpty)
                        Text(
                          statusText,
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      Text(
                        '仅本地处理，不上传',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildDebugDrawer() {
    final cs = Theme.of(context).colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    return Drawer(
      width: math.min(480, screenWidth * 0.88),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Debug · 原始 RSS 新闻清单',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _debugLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _debugError != null
                      ? Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(_debugError!, style: TextStyle(color: cs.error)),
                        )
                      : _debugData == null
                          ? const Center(child: Text('点击 Debug 加载数据'))
                          : ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                Text(
                                  '日期：${_debugData!.date} · 共 ${_debugData!.totalCandidates} 条候选',
                                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                                ),
                                const SizedBox(height: 10),
                                for (final bucket in _debugData!.buckets) ...[
                                  Padding(
                                    padding: const EdgeInsets.only(top: 12, bottom: 6),
                                    child: Text(
                                      '${bucket.label}（${bucket.candidates.length} 条）',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  for (final c in bucket.candidates)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 10),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          InkWell(
                                            onTap: () => launchUrl(Uri.parse(c.url)),
                                            child: Text(
                                              '${c.title} ↗',
                                              style: TextStyle(
                                                color: cs.primary,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13.5,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '${c.source} · ${c.published}',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ],
                            ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    final digest = _digest;
    final keys = digest?.domainKeys ?? const <String>[];
    final subtitleText = _loading
        ? '正在加载…'
        : digest != null
            ? '${digest.date} · ${digest.mode}'
            : '加载失败';

    final langSwitcher = SegmentedButton<String>(
      segments: const [
        ButtonSegment(value: 'zh', label: Text('中', style: TextStyle(fontSize: 12.5))),
        ButtonSegment(value: 'ja', label: Text('日', style: TextStyle(fontSize: 12.5))),
        ButtonSegment(value: 'en', label: Text('英', style: TextStyle(fontSize: 12.5))),
      ],
      selected: {_lang},
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: isCompact ? 8 : 10)),
      ),
      onSelectionChanged: (sel) {
        final next = sel.first;
        if (next == _lang) return;
        setState(() {
          _lang = next;
          _debugData = null;
        });
        _loadDigest();
      },
    );

    final refreshBtn = IconButton(
      onPressed: _loadDigest,
      icon: const Icon(Icons.refresh, size: 20),
      tooltip: '刷新今日新闻',
      visualDensity: VisualDensity.compact,
    );

    final debugBtn = OutlinedButton(
      onPressed: () {
        _scaffoldKey.currentState?.openEndDrawer();
        _loadDebugRaw();
      },
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 14),
      ),
      child: Text('Debug', style: TextStyle(fontSize: isCompact ? 12.5 : 13)),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _goToPage(_currentIndex - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _goToPage(_currentIndex + 1),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffoldKey,
          endDrawer: _buildDebugDrawer(),
          body: Stack(
            children: [
              SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 780),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(isCompact ? 14 : 16, isCompact ? 10 : 16, isCompact ? 14 : 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (isCompact) ...[
                            Row(
                              children: [
                                const Expanded(
                                  child: Text(
                                    'Daily News Tutor',
                                    style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.4,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                refreshBtn,
                                const SizedBox(width: 4),
                                debugBtn,
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    subtitleText,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                langSwitcher,
                              ],
                            ),
                          ] else
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Daily News Tutor',
                                        style: TextStyle(
                                          fontSize: 21,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.4,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _loading
                                            ? '正在加载…'
                                            : digest != null
                                                ? '${digest.date} · 模式：${digest.mode}'
                                                : '加载失败',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                langSwitcher,
                                const SizedBox(width: 6),
                                refreshBtn,
                                const SizedBox(width: 2),
                                debugBtn,
                              ],
                            ),
                          SizedBox(height: isCompact ? 10 : 14),
                          if (_loading)
                            const Expanded(
                              child: Center(child: CircularProgressIndicator()),
                            )
                          else if (_error != null)
                            Expanded(
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text('无法加载数据：$_error'),
                                    const SizedBox(height: 12),
                                    FilledButton(
                                      onPressed: _loadDigest,
                                      child: const Text('重试'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else ...[
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: List.generate(keys.length, (i) {
                                  final k = keys[i];
                                  final active = i == _currentIndex;
                                  return Padding(
                                    padding: EdgeInsets.only(right: i == keys.length - 1 ? 0 : 8),
                                    child: ChoiceChip(
                                      label: Text(
                                        domainLabelFor(k, _lang),
                                        style: TextStyle(fontSize: isCompact ? 13 : 13.5),
                                      ),
                                      visualDensity: isCompact ? VisualDensity.compact : VisualDensity.standard,
                                      selected: active,
                                      onSelected: (_) => _goToPage(i),
                                      showCheckmark: false,
                                      shape: const StadiumBorder(),
                                    ),
                                  );
                                }),
                              ),
                            ),
                            SizedBox(height: isCompact ? 8 : 10),
                            Expanded(
                              child: PageView.builder(
                                controller: _pageController,
                                itemCount: keys.length,
                                onPageChanged: _onPageChanged,
                                itemBuilder: (_, idx) {
                                  final k = keys[idx];
                                  return _buildCard(digest!.itemsByDomain[k], k);
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (!_loading && _error == null && keys.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildRecDock(),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AsrModalDialog extends StatefulWidget {
  const _AsrModalDialog({
    required this.item,
    required this.wavPath,
    required this.asrService,
    required this.lang,
  });

  final DomainItem item;
  final String wavPath;
  final AsrService asrService;
  final String lang;

  @override
  State<_AsrModalDialog> createState() => _AsrModalDialogState();
}

class _AsrModalDialogState extends State<_AsrModalDialog> {
  bool _loading = true;
  String? _error;
  AsrResult? _asrResult;
  DiffReport? _report;
  int? _selectedIssueIndex;
  Timer? _elapsedTimer;
  double _elapsedSec = 0;

  @override
  void initState() {
    super.initState();
    _runRecognition();
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    super.dispose();
  }

  Future<void> _runRecognition() async {
    _elapsedTimer?.cancel();
    final startedAt = DateTime.now();
    setState(() {
      _loading = true;
      _error = null;
      _asrResult = null;
      _report = null;
      _selectedIssueIndex = null;
      _elapsedSec = 0;
    });
    _elapsedTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted || !_loading) return;
      setState(() {
        _elapsedSec = DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
      });
    });

    try {
      final res = await widget.asrService.transcribeWav(
        widget.wavPath,
        language: widget.lang,
      );
      final report = DiffService.compare(
        title: widget.item.sentence,
        body: widget.item.summary,
        transcript: res.text,
        lang: widget.lang,
      );
      _elapsedTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _asrResult = res;
        _report = report;
      });
    } catch (e) {
      _elapsedTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Widget _buildTokenText(List<DiffToken> tokens, TextStyle baseStyle) {
    final cs = Theme.of(context).colorScheme;
    return Text.rich(
      TextSpan(
        style: baseStyle,
        children: tokens.map<InlineSpan>((tok) {
          switch (tok.kind) {
            case DiffKind.ok:
              return TextSpan(text: tok.displayChar);
            case DiffKind.del:
              return TextSpan(
                text: tok.displayChar,
                style: baseStyle.copyWith(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                  decoration: TextDecoration.lineThrough,
                  decorationColor: cs.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              );
            case DiffKind.homophone:
              return WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: Tooltip(
                  message: '同音字已忽略（听到「${tok.heardChar ?? ''}」）',
                  child: Text(
                    tok.displayChar,
                    style: baseStyle.copyWith(
                      decoration: TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.dotted,
                      decorationColor: cs.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              );
            case DiffKind.ins:
              return TextSpan(
                text: tok.displayChar,
                style: baseStyle.copyWith(
                  color: Colors.amber.shade900,
                  backgroundColor: Colors.amber.withValues(alpha: 0.22),
                ),
              );
            case DiffKind.sub:
              final idx = tok.issueIndex;
              final selected = idx != null && idx == _selectedIssueIndex;
              return WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () {
                      if (idx == null) return;
                      setState(() {
                        _selectedIssueIndex = _selectedIssueIndex == idx ? null : idx;
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: selected ? 0.28 : 0.14),
                        borderRadius: BorderRadius.circular(4),
                        border: selected
                            ? Border.all(color: Colors.red.shade700, width: 1.2)
                            : null,
                      ),
                      child: Text(
                        tok.displayChar,
                        style: baseStyle.copyWith(
                          color: Colors.red.shade700,
                          fontWeight: FontWeight.w700,
                          decoration: TextDecoration.underline,
                          decorationColor: Colors.red.shade400,
                        ),
                      ),
                    ),
                  ),
                ),
              );
          }
        }).toList(),
      ),
    );
  }

  Widget _buildLegendItem(Color color, String label, {bool strikethrough = false, bool dotted = false}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: strikethrough || dotted ? Colors.transparent : color.withValues(alpha: 0.28),
            border: Border.all(color: color, width: 1.2),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final report = _report;
    final res = _asrResult;
    final selectedIssue = (report != null &&
            _selectedIssueIndex != null &&
            _selectedIssueIndex! < report.issues.length)
        ? report.issues[_selectedIssueIndex!]
        : null;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Pinned header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 14),
              decoration: BoxDecoration(
                color: cs.surface,
                border: Border(bottom: BorderSide(color: cs.outlineVariant)),
              ),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '本地语音识别 · 逐字发音纠错（SenseVoiceSmall）',
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 20),
                    tooltip: '关闭',
                  ),
                ],
              ),
            ),
            // Body
            Flexible(
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 18),
                          const Text(
                            '正在本机离线识别…（首次加载模型约需几秒）',
                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '已用时 ${_elapsedSec.toStringAsFixed(1)}s · 音频全程保留在本地，不上传',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    )
                  : _error != null
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.error_outline, color: cs.error, size: 20),
                                  const SizedBox(width: 8),
                                  Text(
                                    '本地识别失败',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: cs.error,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: cs.errorContainer.withValues(alpha: 0.35),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: SelectableText(
                                  _error!,
                                  style: TextStyle(fontSize: 12.5, color: cs.onSurface, height: 1.5),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '如果是缺少模型文件，请确认以下两个文件已放在 app/assets/models/sense_voice/ 目录：\n'
                                '• model.int8.onnx\n'
                                '• tokens.txt',
                                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant, height: 1.5),
                              ),
                              const SizedBox(height: 16),
                              Align(
                                alignment: Alignment.centerRight,
                                child: FilledButton.icon(
                                  onPressed: _runRecognition,
                                  icon: const Icon(Icons.refresh, size: 18),
                                  label: const Text('重试'),
                                ),
                              ),
                            ],
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Elapsed badge
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '本次本机识别耗时 ${((res?.elapsedMs ?? 0) / 1000.0).toStringAsFixed(2)}s · 音频未上传',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              // Score card
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: cs.outlineVariant),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Text(
                                      '${report!.accuracyPct}%',
                                      style: TextStyle(
                                        fontSize: 36,
                                        fontWeight: FontWeight.w800,
                                        color: report.accuracyPct >= 85
                                            ? cs.primary
                                            : (report.accuracyPct >= 70 ? Colors.orange.shade700 : Colors.red.shade700),
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            report.praise,
                                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            '准确 ${report.okCount} / ${report.totalRefChars} 字'
                                            ' · 可能错读 ${report.subCount}'
                                            ' · 漏读 ${report.delCount}'
                                            ' · 多读 ${report.insCount}'
                                            ' · 已忽略同音 ${report.homCount}',
                                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Clickable issue chips
                              if (report.issues.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                Text(
                                  '点击核对（${report.issues.length} 处可能错读）',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: List.generate(report.issues.length, (i) {
                                    final iss = report.issues[i];
                                    final active = _selectedIssueIndex == i;
                                    return ActionChip(
                                      label: Text('「${iss.refChar}」→「${iss.heardChar}」'),
                                      backgroundColor: active
                                          ? Colors.red.withValues(alpha: 0.22)
                                          : Colors.red.withValues(alpha: 0.08),
                                      side: BorderSide(
                                        color: active ? Colors.red.shade700 : Colors.red.withValues(alpha: 0.35),
                                      ),
                                      labelStyle: TextStyle(
                                        fontSize: 12.5,
                                        color: Colors.red.shade800,
                                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _selectedIssueIndex = active ? null : i;
                                        });
                                      },
                                    );
                                  }),
                                ),
                              ],
                              // Selected issue detail card
                              if (selectedIssue != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: Colors.red.withValues(alpha: 0.07),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '原字「${selectedIssue.refChar}」→ 模型听到「${selectedIssue.heardChar}」',
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.red.shade800,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '位置：${selectedIssue.section} · 上下文：…${selectedIssue.contextSnippet}…',
                                              style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        onPressed: () => setState(() => _selectedIssueIndex = null),
                                        icon: const Icon(Icons.close, size: 16),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              // Legend
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 14,
                                runSpacing: 6,
                                children: [
                                  _buildLegendItem(Colors.red.shade600, '可能错读（点击查看）'),
                                  _buildLegendItem(cs.onSurfaceVariant, '漏读（删除线）', strikethrough: true),
                                  _buildLegendItem(Colors.amber.shade800, '多读'),
                                  _buildLegendItem(cs.onSurfaceVariant, '同音已忽略（虚线）', dotted: true),
                                ],
                              ),
                              const SizedBox(height: 10),
                              // Diff text area
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: cs.surface,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: cs.outlineVariant),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _buildTokenText(
                                      report.titleTokens,
                                      TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        height: 1.55,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    if (report.bodyTokens.isNotEmpty) ...[
                                      const SizedBox(height: 12),
                                      Divider(color: cs.outlineVariant, height: 1),
                                      const SizedBox(height: 12),
                                      _buildTokenText(
                                        report.bodyTokens,
                                        TextStyle(
                                          fontSize: 15.5,
                                          height: 1.85,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              // Collapsible raw transcript
                              Container(
                                decoration: BoxDecoration(
                                  border: Border.all(color: cs.outlineVariant),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: ExpansionTile(
                                  title: Text(
                                    widget.lang == 'ja' ? '原始识别文本（日语）' : (widget.lang == 'en' ? '原始识别文本（英语）' : '原始识别文本（已转简体）'),
                                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant),
                                  ),
                                  shape: const Border(),
                                  collapsedShape: const Border(),
                                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                                  children: [
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: SelectableText(
                                        report.rawTranscript.isEmpty ? '（未识别到文本）' : report.rawTranscript,
                                        style: TextStyle(fontSize: 13, height: 1.6, color: cs.onSurface),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
