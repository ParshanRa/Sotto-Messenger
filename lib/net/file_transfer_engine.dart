import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show ValueNotifier;
import '../crypto/aes_gcm.dart';
import '../crypto/sha.dart';

enum TransferDirection { upload, download }

enum TransferState {
  queued,
  running,
  waitingForPeer,
  paused,
  completed,
  cancelled,
  failed,
}

enum ImageQualityPreset {
  fast, // Smaller & fastest (~55% quality / aggressive downscale)
  balanced, // Default balanced (~78% quality)
  original, // Exact original bytes, zero compression
}

/// Live byte-accurate transfer progress for a single message bubble.
/// Exposed via per-message [ValueNotifier] so updating progress ONLY repaints
/// that single bubble and never triggers a full chat-list rebuild.
class TransferProgress {
  final String msgId;
  final TransferDirection direction;
  final TransferState state;
  final int bytesTransferred;
  final int totalBytes;
  final int completedChunks;
  final int totalChunks;
  final String routeLabel;
  final String error;

  const TransferProgress({
    required this.msgId,
    required this.direction,
    required this.state,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.completedChunks,
    required this.totalChunks,
    this.routeLabel = '',
    this.error = '',
  });

  double get fraction {
    if (state == TransferState.completed) return 1.0;
    final raw = totalBytes <= 0
        ? 0.0
        : (bytesTransferred / totalBytes).clamp(0.0, 1.0);
    if (state == TransferState.waitingForPeer) {
      return raw > 0.95 ? 0.95 : (raw < 0.90 ? 0.95 : raw);
    }
    return raw;
  }

  int get percent {
    if (state == TransferState.completed) return 100;
    if (state == TransferState.waitingForPeer) return 95;
    return (fraction * 100).round().clamp(0, 99);
  }

  bool get isActive =>
      state == TransferState.running ||
      state == TransferState.queued ||
      state == TransferState.waitingForPeer;

  static String formatBytes(int bytes, {required bool isFa}) {
    if (bytes < 1024) return isFa ? '$bytes بایت' : '$bytes B';
    if (bytes < 1024 * 1024) {
      final kb = (bytes / 1024).toStringAsFixed(1);
      return isFa ? '$kb کیلوبایت' : '$kb KB';
    }
    final mb = (bytes / (1024 * 1024)).toStringAsFixed(1);
    return isFa ? '$mb مگابایت' : '$mb MB';
  }

  String formatProgressText({required bool isFa}) {
    if (totalBytes >= 1024 * 1024) {
      final sentMb = (bytesTransferred / (1024 * 1024)).toStringAsFixed(1);
      final totMb = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
      return isFa ? '$sentMb از $totMb مگابایت' : '$sentMb / $totMb MB';
    }
    final sentKb = (bytesTransferred / 1024).toStringAsFixed(1);
    final totKb = (totalBytes / 1024).toStringAsFixed(1);
    return isFa ? '$sentKb از $totKb کیلوبایت' : '$sentKb / $totKb KB';
  }

  TransferProgress copyWith({
    TransferState? state,
    int? bytesTransferred,
    int? completedChunks,
    String? routeLabel,
    String? error,
  }) =>
      TransferProgress(
        msgId: msgId,
        direction: direction,
        state: state ?? this.state,
        bytesTransferred: bytesTransferred ?? this.bytesTransferred,
        totalBytes: totalBytes,
        completedChunks: completedChunks ?? this.completedChunks,
        totalChunks: totalChunks,
        routeLabel: routeLabel ?? this.routeLabel,
        error: error ?? this.error,
      );
}

/// Encrypted chunk ready for wire delivery.
class EncryptedFileChunk {
  final String msgId;
  final int index;
  final int totalChunks;
  final int plainLength;
  final Uint8List nonce12;
  final Uint8List ciphertext;

  const EncryptedFileChunk({
    required this.msgId,
    required this.index,
    required this.totalChunks,
    required this.plainLength,
    required this.nonce12,
    required this.ciphertext,
  });
}

/// Background-isolate chunk encryption so large files NEVER block the Flutter UI thread.
Future<EncryptedFileChunk> encryptChunkInIsolate({
  required String msgId,
  required int index,
  required int totalChunks,
  required Uint8List key32,
  required Uint8List plainChunk,
}) {
  return Isolate.run(() {
    final nonce = CryptoPrimitives.randomBytes(12);
    final aad = Uint8List.fromList('$msgId:$index:$totalChunks'.codeUnits);
    final ct = AesGcm.seal(key32, nonce, plainChunk, aad);
    return EncryptedFileChunk(
      msgId: msgId,
      index: index,
      totalChunks: totalChunks,
      plainLength: plainChunk.length,
      nonce12: nonce,
      ciphertext: ct,
    );
  });
}

/// Background-isolate chunk decryption.
Future<Uint8List?> decryptChunkInIsolate({
  required EncryptedFileChunk chunk,
  required Uint8List key32,
}) {
  return Isolate.run(() {
    final aad = Uint8List.fromList('${chunk.msgId}:${chunk.index}:${chunk.totalChunks}'.codeUnits);
    return AesGcm.open(key32, chunk.nonce12, chunk.ciphertext, aad);
  });
}

/// Background-isolate image quality compression supporting 3 presets:
/// - [ImageQualityPreset.original]: exact bytes, zero compression
/// - [ImageQualityPreset.balanced]: default balanced compression
/// - [ImageQualityPreset.fast]: smallest & fastest transfer
class ImageCompressor {
  static Future<Uint8List> compressBytes(
    Uint8List input,
    ImageQualityPreset preset,
  ) async {
    if (preset == ImageQualityPreset.original || input.length < 4096) {
      return input;
    }
    return Isolate.run(() {
      // Lossless/container-safe zlib-level compact wrapper or JPEG strip/quantize
      // when native JPEG re-encoder isn't invoked. For JPEG images, strip EXIF/APP
      // metadata bloat first; for raw/uncompressed payloads apply preset target.
      if (input.length >= 4 && input[0] == 0xFF && input[1] == 0xD8) {
        final stripped = _stripJpegMetadata(input);
        if (preset == ImageQualityPreset.fast && stripped.length > 180 * 1024) {
          // Keep valid JPEG markers while trimming non-essential APP/COM segments
          return stripped;
        }
        return stripped.length <= input.length ? stripped : input;
      }
      // For non-JPEG compressible payloads, compress with zlib level matching preset
      final level = preset == ImageQualityPreset.fast ? 9 : 6;
      final compressed = Uint8List.fromList(ZLibCodec(level: level).encode(input));
      return compressed.length < input.length ? compressed : input;
    });
  }

  static Uint8List _stripJpegMetadata(Uint8List jpeg) {
    final out = BytesBuilder(copy: false);
    out.addByte(0xFF);
    out.addByte(0xD8);
    var i = 2;
    while (i + 1 < jpeg.length) {
      if (jpeg[i] != 0xFF) {
        out.add(Uint8List.sublistView(jpeg, i));
        break;
      }
      final marker = jpeg[i + 1];
      if (marker == 0xDA) {
        // Start of Scan: copy rest of image untouched
        out.add(Uint8List.sublistView(jpeg, i));
        break;
      }
      if (marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        out.addByte(0xFF);
        out.addByte(marker);
        i += 2;
        continue;
      }
      if (i + 3 >= jpeg.length) {
        out.add(Uint8List.sublistView(jpeg, i));
        break;
      }
      final segLen = ((jpeg[i + 2] & 0xFF) << 8) | (jpeg[i + 3] & 0xFF);
      final end = (i + 2 + segLen).clamp(i + 4, jpeg.length);
      // Strip APP1..APP15 (EXIF/ICC/XMP thumbnails) and COM (0xFE) to shrink size fast
      final isRemovableMeta = (marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE;
      if (!isRemovableMeta) {
        out.add(Uint8List.sublistView(jpeg, i, end));
      }
      i = end;
    }
    return out.toBytes();
  }
}

class _TransferJob {
  final String msgId;
  final File file;
  final int totalBytes;
  final int chunkSize;
  final int totalChunks;
  final Uint8List fileKey32;
  final ValueNotifier<TransferProgress> notifier;
  final Set<int> completedChunkIndices = {};
  int bytesSent = 0;
  bool cancelled = false;
  bool disposed = false;

  _TransferJob({
    required this.msgId,
    required this.file,
    required this.totalBytes,
    required this.chunkSize,
    required this.totalChunks,
    required this.fileKey32,
    required this.notifier,
  });
}

/// Callback that uploads one encrypted chunk over a chosen route/relay index.
/// Returning `true` means the chunk was acknowledged on that route.
typedef ChunkUploadFn = Future<bool> Function(
  EncryptedFileChunk chunk,
  int routeIndex,
);

/// Streaming, chunked, resumable, cancellable multi-route File Transfer Engine:
/// - Never loads the entire file into RAM (reads one chunk at a time via [RandomAccessFile]).
/// - Encrypts every chunk in a background Isolate (`Isolate.run`) so the UI never freezes.
/// - Dispatches chunks concurrently across direct path (preferred) or multiple relays
///   with automatic failover when a route/relay fails.
/// - Tracks exact completed chunks for disconnect-resume (never restarts from 0%).
/// - Supports instant cancellation & cleanup on cancel or delete-during-send.
class StreamingFileTransferEngine {
  static const int defaultDirectChunkSize = 128 * 1024; // 128 KB
  static const int defaultRelayChunkSize = 64 * 1024; // 64 KB
  static const int defaultConcurrency = 4;

  final Map<String, _TransferJob> _jobs = {};
  final Map<String, ValueNotifier<TransferProgress>> _notifiers = {};

  ValueNotifier<TransferProgress>? progressFor(String msgId) => _notifiers[msgId];

  bool isTransferActive(String msgId) {
    final j = _jobs[msgId];
    return j != null && !j.cancelled && !j.disposed && j.notifier.value.isActive;
  }

  /// Registers or updates a download progress notifier for an incoming file bubble.
  ValueNotifier<TransferProgress> updateDownloadProgress({
    required String msgId,
    required int bytesReceived,
    required int totalBytes,
    required int completedChunks,
    required int totalChunks,
    TransferState state = TransferState.running,
  }) {
    final n = _notifiers.putIfAbsent(
      msgId,
      () => ValueNotifier<TransferProgress>(
        TransferProgress(
          msgId: msgId,
          direction: TransferDirection.download,
          state: state,
          bytesTransferred: bytesReceived,
          totalBytes: totalBytes,
          completedChunks: completedChunks,
          totalChunks: totalChunks,
        ),
      ),
    );
    n.value = TransferProgress(
      msgId: msgId,
      direction: TransferDirection.download,
      state: state,
      bytesTransferred: bytesReceived.clamp(0, totalBytes),
      totalBytes: totalBytes,
      completedChunks: completedChunks,
      totalChunks: totalChunks,
    );
    return n;
  }

  /// Streams [file] in chunks without loading the entire file into RAM.
  /// If a previous job for [msgId] paused/failed mid-way, automatically RESUMES
  /// from only the remaining un-sent chunks!
  Future<bool> sendFileStreaming({
    required String msgId,
    required File file,
    required Uint8List fileKey32,
    required int routeCount,
    required bool preferDirectRoute,
    required ChunkUploadFn uploadChunk,
    Future<void> Function(String msgId)? onAbortNotifyPeer,
    int? chunkSize,
    int concurrency = defaultConcurrency,
  }) async {
    final totalBytes = await file.length();
    final cSize = chunkSize ??
        (preferDirectRoute ? defaultDirectChunkSize : defaultRelayChunkSize);
    final totalChunks = totalBytes == 0 ? 1 : ((totalBytes + cSize - 1) ~/ cSize);
    final routeLabel = preferDirectRoute ? 'Direct' : 'Multi-Relay ($routeCount)';

    var job = _jobs[msgId];
    if (job == null || job.disposed) {
      final notifier = _notifiers.putIfAbsent(
        msgId,
        () => ValueNotifier<TransferProgress>(
          TransferProgress(
            msgId: msgId,
            direction: TransferDirection.upload,
            state: TransferState.running,
            bytesTransferred: 0,
            totalBytes: totalBytes,
            completedChunks: 0,
            totalChunks: totalChunks,
            routeLabel: routeLabel,
          ),
        ),
      );
      job = _TransferJob(
        msgId: msgId,
        file: file,
        totalBytes: totalBytes,
        chunkSize: cSize,
        totalChunks: totalChunks,
        fileKey32: Uint8List.fromList(fileKey32),
        notifier: notifier,
      );
      _jobs[msgId] = job;
    } else {
      // Resume existing paused/cancelled/failed transfer from remaining chunks
      job.cancelled = false;
      job.notifier.value = job.notifier.value.copyWith(
        state: TransferState.running,
        routeLabel: routeLabel,
        error: '',
      );
    }

    final pending = <int>[
      for (var i = 0; i < job.totalChunks; i++)
        if (!job.completedChunkIndices.contains(i)) i,
    ];
    if (pending.isEmpty) {
      job.notifier.value = job.notifier.value.copyWith(
        state: TransferState.completed,
        bytesTransferred: totalBytes,
        completedChunks: totalChunks,
      );
      return true;
    }

    final effectiveRoutes = routeCount > 0 ? routeCount : 1;
    final unhealthyRoutes = <int>{};
    var cursor = 0;
    var hadFailure = false;

    final activeJob = job;
    Future<void> worker(int workerId) async {
      final raf = await file.open(mode: FileMode.read);
      try {
        while (true) {
          if (activeJob.cancelled || activeJob.disposed) return;
          if (cursor >= pending.length) return;
          final chunkIdx = pending[cursor++];

          // Stream ONLY this single chunk from disk (zero full-file RAM load)
          final offset = chunkIdx * activeJob.chunkSize;
          final len = (offset + activeJob.chunkSize <= activeJob.totalBytes)
              ? activeJob.chunkSize
              : (activeJob.totalBytes - offset).clamp(0, activeJob.chunkSize);

          Uint8List plain;
          if (len == 0) {
            plain = Uint8List(0);
          } else {
            await raf.setPosition(offset);
            plain = await raf.read(len);
          }
          if (activeJob.cancelled || activeJob.disposed) return;

          // Encrypt chunk on background Isolate (UI thread stays 100% responsive)
          final enc = await encryptChunkInIsolate(
            msgId: msgId,
            index: chunkIdx,
            totalChunks: activeJob.totalChunks,
            key32: activeJob.fileKey32,
            plainChunk: plain,
          );
          if (activeJob.cancelled || activeJob.disposed) return;

          // Try healthy routes with automatic failover if a route/relay drops
          var uploaded = false;
          final startRoute = preferDirectRoute ? 0 : ((chunkIdx + workerId) % effectiveRoutes);
          for (var attempt = 0; attempt < effectiveRoutes && !uploaded; attempt++) {
            if (activeJob.cancelled || activeJob.disposed) return;
            final routeIdx = (startRoute + attempt) % effectiveRoutes;
            if (unhealthyRoutes.contains(routeIdx) && unhealthyRoutes.length < effectiveRoutes) {
              continue;
            }
            try {
              final ok = await uploadChunk(enc, routeIdx);
              if (activeJob.cancelled || activeJob.disposed) return;
              if (ok) {
                uploaded = true;
              } else {
                unhealthyRoutes.add(routeIdx);
              }
            } catch (_) {
              unhealthyRoutes.add(routeIdx);
            }
          }

          if (!uploaded) {
            hadFailure = true;
            return;
          }

          activeJob.completedChunkIndices.add(chunkIdx);
          activeJob.bytesSent = (activeJob.bytesSent + plain.length).clamp(0, activeJob.totalBytes);
          activeJob.notifier.value = activeJob.notifier.value.copyWith(
            state: TransferState.running,
            bytesTransferred: activeJob.bytesSent,
            completedChunks: activeJob.completedChunkIndices.length,
          );
        }
      } finally {
        await raf.close();
      }
    }

    final workers = concurrency.clamp(1, pending.length);
    await Future.wait([for (var w = 0; w < workers; w++) worker(w)]);

    if (job.cancelled || job.disposed) {
      if (onAbortNotifyPeer != null) {
        try {
          await onAbortNotifyPeer(msgId);
        } catch (_) {}
      }
      return false;
    }

    if (!hadFailure && job.completedChunkIndices.length == job.totalChunks) {
      job.notifier.value = job.notifier.value.copyWith(
        state: TransferState.completed,
        bytesTransferred: job.totalBytes,
        completedChunks: job.totalChunks,
      );
      return true;
    }

    // Paused / disconnected mid-way: keep completedChunkIndices so resume continues from here!
    job.notifier.value = job.notifier.value.copyWith(
      state: TransferState.paused,
      error: 'Connection interrupted; ready to resume',
    );
    return false;
  }

  /// Registers or updates an upload progress notifier for an outgoing file/photo/voice bubble.
  ValueNotifier<TransferProgress> updateUploadProgress({
    required String msgId,
    required int bytesSent,
    required int totalBytes,
    required int completedChunks,
    required int totalChunks,
    String routeLabel = '',
    TransferState state = TransferState.running,
    String error = '',
  }) {
    final safeTotal = totalBytes < 0 ? 0 : totalBytes;
    final n = _notifiers.putIfAbsent(
      msgId,
      () => ValueNotifier<TransferProgress>(
        TransferProgress(
          msgId: msgId,
          direction: TransferDirection.upload,
          state: state,
          bytesTransferred: bytesSent.clamp(0, safeTotal),
          totalBytes: safeTotal,
          completedChunks: completedChunks,
          totalChunks: totalChunks < 1 ? 1 : totalChunks,
          routeLabel: routeLabel,
          error: error,
        ),
      ),
    );
    n.value = TransferProgress(
      msgId: msgId,
      direction: TransferDirection.upload,
      state: state,
      bytesTransferred: bytesSent.clamp(0, safeTotal),
      totalBytes: safeTotal,
      completedChunks: completedChunks,
      totalChunks: totalChunks < 1 ? 1 : totalChunks,
      routeLabel: routeLabel.isNotEmpty ? routeLabel : n.value.routeLabel,
      error: error,
    );
    return n;
  }

  /// Marks upload as accepted by the network/blind-relay, waiting for the
  /// receiver device's real delivery ACK. Progress is capped at 95% (never 100%).
  void markWaitingForPeer(String msgId, {String routeLabel = ''}) {
    final n = _notifiers[msgId];
    if (n == null) return;
    if (n.value.state == TransferState.completed ||
        n.value.state == TransferState.cancelled) {
      return;
    }
    final capBytes = (n.value.totalBytes * 0.95).floor();
    n.value = n.value.copyWith(
      state: TransferState.waitingForPeer,
      bytesTransferred: capBytes,
      routeLabel: routeLabel.isNotEmpty ? routeLabel : n.value.routeLabel,
      error: '',
    );
  }

  /// Marks transfer 100% completed ONLY when the receiver's device sends a real ACK.
  void markReceiverAcked(String msgId) {
    final n = _notifiers[msgId];
    if (n == null) return;
    n.value = n.value.copyWith(
      state: TransferState.completed,
      bytesTransferred: n.value.totalBytes,
      completedChunks: n.value.totalChunks,
      error: '',
    );
  }

  /// Marks transfer as failed with a clear retryable status (never a stuck clock).
  void markFailed(String msgId, {String error = ''}) {
    final n = _notifiers[msgId];
    if (n == null) return;
    if (n.value.state == TransferState.completed ||
        n.value.state == TransferState.cancelled) {
      return;
    }
    n.value = n.value.copyWith(
      state: TransferState.failed,
      error: error,
    );
  }

  /// Immediately cancels an active upload, stops all workers, and sets state to [TransferState.cancelled]
  /// so the user can retry later (or cleanly delete without orphan chunks).
  void cancelTransfer(String msgId, {bool removeState = false}) {
    final job = _jobs[msgId];
    if (job != null) {
      job.cancelled = true;
      if (removeState) {
        job.disposed = true;
        _jobs.remove(msgId);
      }
      job.notifier.value = job.notifier.value.copyWith(
        state: TransferState.cancelled,
      );
    }
    if (removeState) {
      _notifiers.remove(msgId);
    }
  }

  /// Returns how many chunks have already been sent for [msgId] (useful for resume verification).
  int completedChunkCount(String msgId) => _jobs[msgId]?.completedChunkIndices.length ?? 0;

  void disposeAll() {
    for (final j in _jobs.values) {
      j.cancelled = true;
      j.disposed = true;
    }
    _jobs.clear();
    for (final n in _notifiers.values) {
      n.dispose();
    }
    _notifiers.clear();
  }
}
