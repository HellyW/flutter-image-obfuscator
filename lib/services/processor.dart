import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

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
    this.paramLabelOverride,
  });

  final ObfuscationAlgorithm algorithm;
  final int tomatoTimes;
  final double logisticKey;
  final String stringKey;
  final double score;
  final int confidence;
  final bool fromUser;
  final Uint8List? previewPng;
  final String? paramLabelOverride;

  ObfuscationOptions get options => ObfuscationOptions(
    tomatoTimes: tomatoTimes,
    logisticKey: logisticKey,
    stringKey: stringKey,
  );

  String get paramLabel =>
      paramLabelOverride ??
      switch (algorithm.keyKind) {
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
          paramLabelOverride: scored.candidate.paramLabelOverride,
          previewPng: scored.preview == null
              ? null
              : encodePng(scored.preview!),
        ),
    ],
  );
}

// ---------------------------------------------------------------------------
// Playground formats: LSB stego cover + phantom tank
// ---------------------------------------------------------------------------

class StegoEmbedRequest {
  const StegoEmbedRequest({
    required this.coverBytes,
    required this.secretBytes,
    required this.tomatoFirst,
  });

  final Uint8List coverBytes;
  final Uint8List secretBytes;
  final bool tomatoFirst;
}

class StegoEmbedResult {
  const StegoEmbedResult({
    required this.pngBytes,
    required this.capacityBytes,
    required this.payloadBytes,
    required this.payloadIsJpeg,
    required this.width,
    required this.height,
  });

  final Uint8List pngBytes;
  final int capacityBytes;
  final int payloadBytes;

  /// True when the secret had to be JPEG-compressed to fit the cover
  /// (extraction then returns that JPEG's pixels, not the original).
  final bool payloadIsJpeg;
  final int width;
  final int height;
}

Future<StegoEmbedResult> stegoEmbedInIsolate(StegoEmbedRequest request) {
  return compute(_stegoEmbed, request);
}

StegoEmbedResult _stegoEmbed(StegoEmbedRequest request) {
  final cover = decodeToPixels(request.coverBytes);
  var secret = decodeToPixels(request.secretBytes);
  if (request.tomatoFirst) {
    secret = processPixels(
      secret,
      ObfuscationAlgorithm.tomato,
      ProcessMode.encrypt,
      const ObfuscationOptions(),
    );
  }
  final capacity = lsbCapacityBytes(cover.width, cover.height);
  var payload = encodePng(secret);
  var payloadIsJpeg = false;
  if (payload.length > capacity) {
    // A PNG secret is often too large for the cover; JPEG q88 keeps
    // it recognisable and usually fits (experiment: 512x384 secret
    // ~15 KB vs 73 KB capacity).
    payload = img.encodeJpg(
      img.Image.fromBytes(
        width: secret.width,
        height: secret.height,
        bytes: Uint8List.fromList(secret.rgba).buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      ),
      quality: 88,
    );
    payloadIsJpeg = true;
  }
  final stego = lsbEmbed(
    cover,
    payload,
    flags: request.tomatoFirst ? lsbFlagTomato : 0,
  );
  return StegoEmbedResult(
    pngBytes: encodePng(stego),
    capacityBytes: capacity,
    payloadBytes: payload.length,
    payloadIsJpeg: payloadIsJpeg,
    width: cover.width,
    height: cover.height,
  );
}

class StegoExtractResult {
  const StegoExtractResult({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.wasTomato,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final bool wasTomato;
}

Future<StegoExtractResult> stegoExtractInIsolate(Uint8List sourceBytes) {
  return compute(_stegoExtract, sourceBytes);
}

StegoExtractResult _stegoExtract(Uint8List sourceBytes) {
  final image = decodeToPixels(sourceBytes);
  final extracted = lsbExtract(image);
  var secret = decodeToPixels(extracted.payload);
  final wasTomato = extracted.flags & lsbFlagTomato != 0;
  if (wasTomato) {
    secret = processPixels(
      secret,
      ObfuscationAlgorithm.tomato,
      ProcessMode.decrypt,
      const ObfuscationOptions(),
    );
  }
  return StegoExtractResult(
    pngBytes: encodePng(secret),
    width: secret.width,
    height: secret.height,
    wasTomato: wasTomato,
  );
}

class PhantomRequest {
  const PhantomRequest({required this.whiteBytes, required this.blackBytes});

  final Uint8List whiteBytes;
  final Uint8List blackBytes;
}

class PhantomResult {
  const PhantomResult({
    required this.pngBytes,
    required this.width,
    required this.height,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
}

Future<PhantomResult> phantomInIsolate(PhantomRequest request) {
  return compute(_phantom, request);
}

PhantomResult _phantom(PhantomRequest request) {
  var white = decodeToPixels(request.whiteBytes);
  final black = decodeToPixels(request.blackBytes);
  // Cap the long edge so the alpha PNG stays a reasonable size.
  final longEdge = white.width > white.height ? white.width : white.height;
  if (longEdge > 2048) {
    final scale = 2048 / longEdge;
    white = resizeBilinear(
      white,
      (white.width * scale).round(),
      (white.height * scale).round(),
    );
  }
  final phantom = phantomTank(white, black);
  return PhantomResult(
    pngBytes: encodePng(phantom),
    width: phantom.width,
    height: phantom.height,
  );
}

// ---------------------------------------------------------------------------
// Smart local redaction （智能打码）
// ---------------------------------------------------------------------------

class RedactRequest {
  const RedactRequest({
    required this.sourceBytes,
    required this.regions,
    required this.method,
    required this.key,
    required this.restore,
  });

  final Uint8List sourceBytes;
  final List<SensitiveRegion> regions;
  final RedactMethod method;
  final String key;

  /// True: undo a reversible redaction instead of applying one.
  final bool restore;
}

class RedactResult {
  const RedactResult({
    required this.pngBytes,
    required this.width,
    required this.height,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
}

Future<RedactResult> redactInIsolate(RedactRequest request) {
  return compute(_redact, request);
}

RedactResult _redact(RedactRequest request) {
  final source = decodeToPixels(request.sourceBytes);
  final result = request.restore
      ? restoreRedaction(source, request.regions, key: request.key)
      : applyRedaction(
          source,
          request.regions,
          method: request.method,
          key: request.key,
        );
  return RedactResult(
    pngBytes: encodePng(result),
    width: source.width,
    height: source.height,
  );
}
