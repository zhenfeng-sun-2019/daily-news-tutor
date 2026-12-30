import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

class AsrResult {
  const AsrResult({
    required this.text,
    required this.elapsedMs,
  });

  final String text;
  final int elapsedMs;
}

class AsrService {
  static const String _assetDir = 'assets/models/sense_voice';
  static const String _modelFile = 'model.int8.onnx';
  static const String _tokensFile = 'tokens.txt';

  String? _cachedModelPath;
  String? _cachedTokensPath;

  Future<(String, String)> _ensureModelFiles() async {
    if (_cachedModelPath != null && _cachedTokensPath != null) {
      if (File(_cachedModelPath!).existsSync() && File(_cachedTokensPath!).existsSync()) {
        return (_cachedModelPath!, _cachedTokensPath!);
      }
    }

    final supportDir = await getApplicationSupportDirectory();
    final targetDir = Directory('${supportDir.path}/sense_voice');
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }

    final modelDst = File('${targetDir.path}/$_modelFile');
    final tokensDst = File('${targetDir.path}/$_tokensFile');

    if (!modelDst.existsSync() || modelDst.lengthSync() < 1024 * 1024) {
      final data = await rootBundle.load('$_assetDir/$_modelFile');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      await modelDst.writeAsBytes(bytes, flush: true);
    }

    if (!tokensDst.existsSync() || tokensDst.lengthSync() < 100) {
      final data = await rootBundle.load('$_assetDir/$_tokensFile');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      await tokensDst.writeAsBytes(bytes, flush: true);
    }

    _cachedModelPath = modelDst.path;
    _cachedTokensPath = tokensDst.path;
    return (modelDst.path, tokensDst.path);
  }

  Future<AsrResult> transcribeWav(String wavPath, {String language = 'zh'}) async {
    final sw = Stopwatch()..start();
    final (modelPath, tokensPath) = await _ensureModelFiles();

    // Run ONNX inference in a background isolate so the UI never freezes.
    final text = await Isolate.run(() async {
      await sherpa_onnx.initBindingsAsync();
      final senseVoice = sherpa_onnx.OfflineSenseVoiceModelConfig(
        model: modelPath,
        language: language,
        useInverseTextNormalization: true,
      );
      final modelConfig = sherpa_onnx.OfflineModelConfig(
        senseVoice: senseVoice,
        tokens: tokensPath,
        numThreads: 2,
        debug: false,
      );
      final config = sherpa_onnx.OfflineRecognizerConfig(model: modelConfig);
      final recognizer = sherpa_onnx.OfflineRecognizer(config);
      try {
        final waveData = sherpa_onnx.readWave(wavPath);
        final stream = recognizer.createStream();
        try {
          stream.acceptWaveform(
            samples: waveData.samples,
            sampleRate: waveData.sampleRate,
          );
          recognizer.decode(stream);
          final result = recognizer.getResult(stream);
          return result.text.trim();
        } finally {
          stream.free();
        }
      } finally {
        recognizer.free();
      }
    });

    sw.stop();
    return AsrResult(text: text, elapsedMs: sw.elapsedMilliseconds);
  }
}
