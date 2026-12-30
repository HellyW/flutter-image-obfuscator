import 'package:flutter/foundation.dart';

import '../obfuscation/obfuscation.dart';
import 'image_codec.dart';
import 'recognizer.dart';

/// One unit of work for the background isolate. All fields are sendable
/// across isolates.
class ProcessRequest {
  const ProcessRequest({
    required this.sourceBytes,
    required this.algorithm,
    required this.mode,
    required this.tomatoTimes,
    required this.logisticKey,
    required this.stringKey,
  });

  final Uint8List sourceBytes;
  final ObfuscationAlgorithm algorithm;
  final ProcessMode mode;
  final int tomatoTimes;
  final double logisticKey;
  final String stringKey;
}

class ProcessResult {
  const ProcessResult({
    required this.pngBytes,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.resultWidth,
    required this.resultHeight,
  });

  final Uint8List pngBytes;
  final int sourceWidth;
  final int sourceHeight;
  final int resultWidth;
  final int resultHeight;
}

/// Decodes, processes and PNG-encodes in a background isolate so large
/// images never block the UI. Errors are rethrown to the caller.
Future<ProcessResult> processInIsolate(ProcessRequest request) {
  return compute(_process, request);
}

ProcessResult _process(ProcessRequest request) {
  final source = decodeToPixels(request.sourceBytes);
  final result = processPixels(
    source,
    request.algorithm,
    request.mode,
    ObfuscationOptions(
      tomatoTimes: request.tomatoTimes,
      logisticKey: request.logisticKey,
      stringKey: request.stringKey,
    ),
  );
  return ProcessResult(
    pngBytes: encodePng(result),
    sourceWidth: source.width,
    sourceHeight: source.height,
    resultWidth: result.width,
    resultHeight: result.height,
  );
}

/// One recognised candidate as returned to the UI isolate: plain
/// sendable fields plus a PNG preview thumbnail.
class RecognisedCandidate {
  const RecognisedCandidate({
    required this.algorithm,
    required this.tomatoTimes,
    required this.logisticKey,
    required this.stringKey,
    required this.score,
    required this.confidence,
    required this.fromUser,
    required this.previewPng,
  });

  final ObfuscationAlgorithm algorithm;
  final int tomatoTimes;
  final double logisticKey;
  final String stringKey;
  final double score;
  final int confidence;
  final bool fromUser;
  final Uint8List? previewPng;

  ObfuscationOptions get options => ObfuscationOptions(
    tomatoTimes: tomatoTimes,
    logisticKey: logisticKey,
    stringKey: stringKey,
  );

  String get paramLabel => switch (algorithm.keyKind) {
    KeyKind.none => '次数 ×$tomatoTimes',
    KeyKind.logisticDecimal => '密钥 $logisticKey',
    KeyKind.string => stringKey.isEmpty ? '空密钥' : '密钥 $stringKey',
  };

  String get label => '${algorithm.displayName} · $paramLabel';
}

class RecogniseResult {
  const RecogniseResult({required this.candidates, required this.reliable});

  /// Top candidates, best first (at most 5).
  final List<RecognisedCandidate> candidates;
  final bool reliable;
}

class _RecogniseRequest {
  const _RecogniseRequest({required this.sourceBytes, required this.extra});

  final Uint8List sourceBytes;

  /// User parameters (presets / history) as
  /// (algorithm, tomatoTimes, logisticKey, stringKey) records.
  final List<(ObfuscationAlgorithm, int, double, String)> extra;
}

/// Auto-recognition in a background isolate: decode once, trial the
/// candidate set by sampled inverse mapping (see recognizer.dart).
Future<RecogniseResult> recogniseInIsolate(
  Uint8List sourceBytes, {
  List<(ObfuscationAlgorithm, int, double, String)> extra = const [],
}) {
  return compute(
    _recognise,
    _RecogniseRequest(sourceBytes: sourceBytes, extra: extra),
  );
}

RecogniseResult _recognise(_RecogniseRequest request) {
  final source = decodeToPixels(request.sourceBytes);
  final outcome = recognizePixels(
    source,
    extra: [
      for (final (algorithm, times, logistic, string) in request.extra)
        RecognitionCandidate(
          algorithm: algorithm,
          options: ObfuscationOptions(
            tomatoTimes: times,
            logisticKey: logistic,
            stringKey: string,
          ),
          fromUser: true,
        ),
    ],
  );
  return RecogniseResult(
    reliable: outcome.reliable,
    candidates: [
      for (final scored in outcome.ranked.take(5))
        RecognisedCandidate(
          algorithm: scored.candidate.algorithm,
          tomatoTimes: scored.candidate.options.tomatoTimes,
          logisticKey: scored.candidate.options.logisticKey,
          stringKey: scored.candidate.options.stringKey,
          score: scored.score,
          confidence: scored.confidence,
          fromUser: scored.candidate.fromUser,
          previewPng: scored.preview == null
              ? null
              : encodePng(scored.preview!),
        ),
    ],
  );
}
