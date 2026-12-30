import 'package:flutter/foundation.dart';

import '../obfuscation/obfuscation.dart';
import 'image_codec.dart';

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
