import 'dart:async';
import 'dart:collection';
import '../crypto/sotto_id.dart';

/// Cooperative cancellation token passed to every concurrent path candidate so
/// losing paths abort cleanly the instant an authenticated winner succeeds.
class PathCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void onCancel(void Function() cb) {
    if (_cancelled) {
      cb();
    } else {
      _listeners.add(cb);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List<void Function()>.from(_listeners)) {
      try {
        cb();
      } catch (_) {}
    }
    _listeners.clear();
  }
}

enum TransportPathKind {
  lan,
  rendezvousDirect,
  dht,
  bluetooth,
  personalBridge,
  blindRelayFallback,
}

class PathAttempt<T> {
  final TransportPathKind kind;
  final int capabilityBit;
  final Future<T?> Function(PathCancelToken token) run;

  const PathAttempt({
    required this.kind,
    required this.capabilityBit,
    required this.run,
  });
}

class ParallelRaceResult<T> {
  final TransportPathKind winnerPath;
  final T value;
  final List<TransportPathKind> cancelledPaths;
  final bool usedBlindRelayFallback;

  const ParallelRaceResult({
    required this.winnerPath,
    required this.value,
    required this.cancelledPaths,
    this.usedBlindRelayFallback = false,
  });
}

/// Races all capability-enabled transport paths in parallel (LAN, Rendezvous+Direct,
/// DHT, Bluetooth, Personal Bridge). The first authenticated path to succeed wins
/// immediately and cancels all remaining attempts. If every direct path fails, falls
/// back to the Blind Relay so messages are never silently lost.
class ParallelPathRace {
  static Future<ParallelRaceResult<T>?> race<T>({
    required List<PathAttempt<T>> attempts,
    int capabilities = SottoCapFlags.defaultAll,
    Future<T?> Function()? blindRelayFallback,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final enabled = attempts
        .where((a) => a.capabilityBit == 0 || (capabilities & a.capabilityBit) != 0)
        .toList();

    if (enabled.isEmpty && blindRelayFallback == null) return null;

    if (enabled.isNotEmpty) {
      final completer = Completer<ParallelRaceResult<T>?>();
      final tokens = <TransportPathKind, PathCancelToken>{};
      var remaining = enabled.length;

      for (final a in enabled) {
        final tok = PathCancelToken();
        tokens[a.kind] = tok;
        unawaited(() async {
          try {
            final res = await a.run(tok);
            if (!completer.isCompleted && res != null && !tok.isCancelled) {
              final cancelled = <TransportPathKind>[];
              for (final entry in tokens.entries) {
                if (entry.key != a.kind) {
                  entry.value.cancel();
                  cancelled.add(entry.key);
                }
              }
              completer.complete(
                ParallelRaceResult<T>(
                  winnerPath: a.kind,
                  value: res,
                  cancelledPaths: cancelled,
                ),
              );
              return;
            }
          } catch (_) {}
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }());
      }

      final directWinner = await completer.future.timeout(
        timeout,
        onTimeout: () {
          for (final t in tokens.values) {
            t.cancel();
          }
          return null;
        },
      );
      if (directWinner != null) return directWinner;
    }

    if (blindRelayFallback != null) {
      final fb = await blindRelayFallback();
      if (fb != null) {
        return ParallelRaceResult<T>(
          winnerPath: TransportPathKind.blindRelayFallback,
          value: fb,
          cancelledPaths: const [],
          usedBlindRelayFallback: true,
        );
      }
    }
    return null;
  }
}

/// Bounded LRU message deduplicator keyed by message ID so parallel delivery
/// paths never deliver the same message twice.
class MessageDeduplicator {
  final int maxEntries;
  final LinkedHashSet<String> _seen = LinkedHashSet<String>();

  MessageDeduplicator({this.maxEntries = 4096});

  /// Returns `true` if [messageId] is new (first time seen), `false` if duplicate.
  bool markIfNew(String messageId) {
    if (messageId.isEmpty) return false;
    if (_seen.contains(messageId)) return false;
    if (_seen.length >= maxEntries) {
      _seen.remove(_seen.first);
    }
    _seen.add(messageId);
    return true;
  }

  bool hasSeen(String messageId) => _seen.contains(messageId);
  int get length => _seen.length;
}
