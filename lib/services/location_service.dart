import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

class LocationStatus {
  const LocationStatus({
    required this.isServiceEnabled,
    required this.permission,
  });

  final bool isServiceEnabled;
  final LocationPermission permission;

  bool get isPermissionGranted =>
      permission == LocationPermission.whileInUse ||
      permission == LocationPermission.always;

  bool get isGranted => isServiceEnabled && isPermissionGranted;

  bool get isPermanentlyDenied =>
      permission == LocationPermission.deniedForever;
}

class LocationService {
  StreamSubscription<Position>? _positionSubscription;

  /// Stream of location service enable/disable status changes (e.g. user toggles GPS in quick settings).
  Stream<ServiceStatus> getServiceStatusStream() =>
      Geolocator.getServiceStatusStream();

  /// Check current status of location service and permissions.
  Future<LocationStatus> checkStatus() async {
    final isEnabled = await Geolocator.isLocationServiceEnabled();
    final permission = await Geolocator.checkPermission();
    return LocationStatus(
      isServiceEnabled: isEnabled,
      permission: permission,
    );
  }

  /// Request permissions and check service.
  Future<LocationStatus> requestPermission() async {
    bool isEnabled = await Geolocator.isLocationServiceEnabled();
    LocationPermission permission = await Geolocator.checkPermission();

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    return LocationStatus(
      isServiceEnabled: isEnabled,
      permission: permission,
    );
  }

  /// Try to fetch current GPS coordinates safely. Returns null if GPS is off or fails.
  Future<Position?> getCurrentPosition({
    Duration timeLimit = const Duration(seconds: 10),
  }) async {
    try {
      final isEnabled = await Geolocator.isLocationServiceEnabled();
      if (!isEnabled) return null;
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        ),
      );
    } catch (e) {
      debugPrint('Error getting current GPS position: $e');
      return null;
    }
  }

  Future<bool> openAppSettings() => Geolocator.openAppSettings();
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();

  void Function(Position position)? _onUpdate;
  void Function(Object error)? _onError;

  /// Streams position updates. Calling it again only swaps the callbacks: stopping
  /// the stream also stops the Android foreground service that keeps the app's
  /// network alive, and it cannot be restarted once the app is in the background.
  Future<void> startTracking({
    required void Function(Position position) onLocationUpdate,
    void Function(Object error)? onError,
  }) async {
    _onUpdate = onLocationUpdate;
    _onError = onError;
    // Subscribe before anything slow, while the app is still in front.
    _positionSubscription ??= _openStream();

    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      _onUpdate?.call(position);
    } catch (e) {
      _onError?.call(e);
    }
  }

  StreamSubscription<Position> _openStream() {
    final LocationSettings locationSettings;
    if (defaultTargetPlatform == TargetPlatform.android) {
      locationSettings = AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        forceLocationManager: false,
        intervalDuration: const Duration(seconds: 10),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationText: 'Raftar Gaddi is active in the background to receive orders',
          notificationTitle: 'You are Online & Ready',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    } else {
      locationSettings = const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
      );
    }

    return Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen(
      (position) => _onUpdate?.call(position),
      onError: (Object e) {
        final report = _onError;
        // A failed stream is dropped so the next start opens a new one.
        stopTracking();
        report == null ? debugPrint('Location stream error: $e') : report(e);
      },
    );
  }

  /// Stop streaming position updates.
  void stopTracking() {
    _positionSubscription?.cancel();
    _positionSubscription = null;
    _onUpdate = null;
    _onError = null;
  }
}

final locationServiceProvider = Provider<LocationService>((ref) {
  final service = LocationService();
  ref.onDispose(service.stopTracking);
  return service;
});
