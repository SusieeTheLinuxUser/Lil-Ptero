import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'secure_storage.dart';

import 'api_client.dart';
import 'credentials.dart';
import 'models.dart';

/// True when [current] is a fresh transition into offline — i.e. we had a
/// previously-seen state for this server and it wasn't already offline.
/// `previous == null` means this is the first poll after (re)start, so
/// there's nothing to compare against yet.
bool shouldNotifyOffline(String? previous, ServerState current) {
  return previous != null && previous != current.name && current == ServerState.offline;
}

// An unknown reading is no evidence that a server started or stopped.
Future<ServerState?> _readState(PterodactylApiClient client, String identifier) async {
  try {
    final state = (await client.getResources(identifier)).currentState;
    return state == ServerState.unknown ? null : state;
  } catch (_) {
    return null;
  }
}

/// Re-checks a server [delay] after a fresh offline reading and returns the
/// state it reports then, or null when the re-check fails (treated as still
/// offline, so a real stop is never missed). A restart passes through offline
/// on its way back up (Wings' boot sync can take seconds on big worlds), so
/// alerting on the first offline reading alone fires false "Server stopped"
/// alerts.
Future<ServerState?> confirmedStateAfter(PterodactylApiClient client, String identifier, Duration delay) async {
  await Future<void>.delayed(delay);
  return _readState(client, identifier);
}

/// Carries a failed server's previous state into the current poll, so a
/// transient error doesn't erase the baseline the next tick compares
/// against. Servers with no previous state stay absent.
void carryForwardPreviousState(
    Map<String, String> currentStates, Map<String, String> lastStates, String identifier) {
  final previous = lastStates[identifier];
  if (previous != null) currentStates[identifier] = previous;
}

/// Parses the persisted last-known-states map. A corrupt or foreign stored
/// value reads as an empty baseline instead of throwing: without a readable
/// baseline the poll records fresh states without alerting, and the baseline
/// write at the end of a successful poll replaces the bad value — so the
/// watcher recovers instead of failing every tick with "Check failed" forever.
Map<String, String> parseLastStates(String? raw) {
  final states = <String, String>{};
  if (raw == null) return states;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      for (final entry in decoded.entries) {
        if (entry.key is String && entry.value is String) {
          states[entry.key as String] = entry.value as String;
        }
      }
    }
  } on FormatException {
    // Not JSON: treat as no baseline.
  }
  return states;
}

/// Posts the liveness text to the persistent notification, swallowing any
/// rejection (the service stopping, Android refusing the notification): a
/// tick must never end in an unhandled async error in the isolate. [post] is
/// injectable for tests.
Future<void> postStatus(Future<void> Function(String status) post, String status) async {
  try {
    await post(status);
  } catch (_) {}
}

/// Entry point for the background service isolate. Must be a public
/// top-level function: the plugin resolves it by callback handle from a
/// separate isolate, and silently does nothing if it can't be resolved.
@pragma('vm:entry-point')
void backgroundServiceEntrypoint(ServiceInstance service) {
  final notifications = FlutterLocalNotificationsPlugin();
  notifications.initialize(
    settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
  );
  service.on('stopService').listen((_) => service.stopSelf());
  // Alert only on stops this run sees happen. States saved before a gap (monitor
  // off, logged out, phone off) would make the first poll report a stop that
  // happened while nothing was watching. Cleared inside the poll's error handling,
  // so a failed clear shows "Check failed" and is retried, never skipped.
  var baselineCleared = false;

  // Stops already alerted in this run, so a failed baseline write cannot make
  // the same stop alert again on every tick.
  final alertedThisRun = <String>{};

  var busy = false;
  Future<void> tick() async {
    if (busy) return; // skip the tick while the previous one is still running
    busy = true;
    try {
      final now = DateTime.now();
      final clock = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      String status;
      try {
        if (!baselineCleared) {
          await BackgroundMonitor._storage.delete(key: BackgroundMonitor._lastStatesKey);
          baselineCleared = true;
        }
        await BackgroundMonitor.pollOnce(notifications, alreadyAlerted: alertedThisRun);
        status = 'Last checked $clock';
      } catch (_) {
        status = 'Check failed at $clock';
      }
      await postStatus((text) async {
        if (service is AndroidServiceInstance) {
          await service.setForegroundNotificationInfo(title: 'Pterodactyl Mobile', content: text);
        }
      }, status);
    } finally {
      busy = false;
    }
  }

  // Poll once now, so the baseline exists before the first 30 s tick: a stop in that
  // window would otherwise have nothing to compare against.
  unawaited(tick());
  Timer.periodic(BackgroundMonitor._pollInterval, (_) => tick());
}

/// Polls every server's status on a timer from an Android foreground
/// service, so a stop/crash is caught even while the app isn't open —
/// same idea as a fitness tracker keeping a live connection to a watch.
/// ponytail: fixed 30s poll via REST rather than N persistent websockets;
/// revisit if per-server push-style status ever becomes available.
class BackgroundMonitor {
  static const _pollInterval = Duration(seconds: 30);
  static const _storage = appSecureStorage;
  static const _lastStatesKey = 'background_monitor_last_states';
  static const _wakeLockChannel = MethodChannel('dev.susiee.lilptero/wake_lock');
  static const _channel = AndroidNotificationDetails(
    'server_status',
    'Server status',
    channelDescription: 'Server stop/crash alerts',
    importance: Importance.high,
  );

  static Future<void> configure({bool autoStartOnBoot = false}) async {
    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: backgroundServiceEntrypoint,
        isForegroundMode: true,
        autoStart: false,
        autoStartOnBoot: autoStartOnBoot,
        // No custom notificationChannelId: the plugin requires that channel to
        // already exist before configure() runs if you supply one — leaving
        // it unset lets it create and use its own default channel instead.
        initialNotificationTitle: 'Pterodactyl Mobile',
        initialNotificationContent: 'Watching your servers',
      ),
      iosConfiguration: IosConfiguration(),
    );
  }

  static Future<void> start() async {
    final service = FlutterBackgroundService();
    // Await the native start call and treat a false result as failure, so a
    // start that doesn't take propagates to the caller (which keeps the
    // Settings switch on its old value). stop() can only send stopService —
    // it cannot confirm the service actually stopped.
    if (!await service.isRunning() && !await service.startService()) {
      throw StateError('Background service did not start');
    }
    // The plugin takes a partial wakelock when the service engine starts and
    // never releases it. startService() can return before the engine has
    // taken the lock, so the platform side releases it again over the next
    // few minutes (cold starts are covered by LilPteroApplication). Best
    // effort: monitoring must not fail because of this.
    _wakeLockChannel.invokeMethod('releasePluginLock').catchError((Object _) => null);
  }

  static Future<void> stop() async {
    final service = FlutterBackgroundService();
    if (await service.isRunning()) service.invoke('stopService');
    // The repeating non-wakeup release alarm is only needed while the watcher
    // runs; cancel it so no alarm delivery restarts the process to release a
    // nonexistent lock. Best effort: stopping must not fail because of this.
    _wakeLockChannel.invokeMethod('cancelReleaseAlarm').catchError((Object _) => null);
  }

  /// One poll pass. [api] is injectable for tests; a created client is closed
  /// here, an injected one stays with its caller. [alreadyAlerted] carries the
  /// stops this run has already alerted on, so a failed baseline write cannot
  /// re-alert the same stop on every tick.
  @visibleForTesting
  static Future<void> pollOnce(FlutterLocalNotificationsPlugin notifications,
      {PterodactylApiClient? api,
      Duration confirmDelay = const Duration(seconds: 20),
      Set<String>? alreadyAlerted}) async {
    final credentials = await Credentials.load();
    // Throw, so the notification says "Check failed" instead of a fresh "Last checked".
    if (credentials == null) throw StateError('Not logged in');

    // A failed read is no baseline, not a dead watcher: the poll still reaches
    // the panel and the baseline write at the end repairs the stored value.
    String? rawLastStates;
    try {
      rawLastStates = await _storage.read(key: _lastStatesKey);
    } catch (_) {
      rawLastStates = null;
    }
    final lastStates = parseLastStates(rawLastStates);

    final ownApi = api == null;
    final client = api ?? PterodactylApiClient(credentials);
    try {
      final servers = await client.listServers();
      final currentStates = <String, String>{};
      // Confirmations start without blocking the scan of later servers: a
      // serial 20 s wait per newly offline server would delay their checks
      // (and the busy guard skips the ticks in between), risking a missed stop.
      final confirmations = <Future<void>>[];
      var checkedAny = false;
      for (final server in servers) {
        final state = await _readState(client, server.identifier);
        if (state == null) {
          carryForwardPreviousState(currentStates, lastStates, server.identifier);
          continue;
        }
        checkedAny = true;
        currentStates[server.identifier] = state.name;
        // The server is seen not-offline: a later stop is a new outage and must
        // be able to alert again, even within the same service run.
        if (state != ServerState.offline) alreadyAlerted?.remove(server.identifier);

        if (shouldNotifyOffline(lastStates[server.identifier], state) &&
            (alreadyAlerted == null || !alreadyAlerted.contains(server.identifier))) {
          confirmations.add(() async {
            final confirmed = await confirmedStateAfter(client, server.identifier, confirmDelay);
            if (confirmed != null) {
              // Persist what the re-check saw, not the transient offline reading:
              // otherwise a later real stop compares against 'offline' and never alerts.
              currentStates[server.identifier] = confirmed.name;
              if (confirmed != ServerState.offline) alreadyAlerted?.remove(server.identifier);
            }
            if (confirmed == null || confirmed == ServerState.offline) {
              // Remember the alert for this run even if the baseline write below
              // fails: otherwise the same stop alerts again on every tick, forever.
              alreadyAlerted?.add(server.identifier);
              try {
                await notifications.show(
                  id: server.identifier.hashCode,
                  title: server.name,
                  body: 'Server stopped',
                  notificationDetails: const NotificationDetails(android: _channel),
                );
              } catch (_) {
                // A failed alert must not skip the remaining servers or the
                // baseline write below — otherwise the same stop alerts again
                // on every tick, forever.
              }
            }
          }());
        }
      }
      await Future.wait(confirmations);
      await _storage.write(key: _lastStatesKey, value: jsonEncode(currentStates));
      if (servers.isNotEmpty && !checkedAny) throw StateError('No server status available');
    } finally {
      if (ownApi) client.close();
    }
  }
}
