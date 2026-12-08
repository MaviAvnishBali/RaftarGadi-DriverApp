import 'dart:async';

import 'package:core/core.dart';
import 'package:design_system/design_system.dart';
import 'package:driver_app/app/router/routes.dart';
import 'package:driver_app/services/driver_alert_service.dart';
import 'package:driver_app/services/location_service.dart';
import 'package:driver_app/session/session_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' show ServiceStatus;
import 'package:go_router/go_router.dart';
import 'package:shared_widgets/shared_widgets.dart';
import 'package:image_picker/image_picker.dart';
import 'package:repositories/repositories.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;
  late final DriverAlertService _alertService;

  bool _isOnline = false;
  bool _isTogglingStatus = false;
  bool _isLoadingDashboard = true;
  bool _isPerformingOrderAction = false;
  Map<String, dynamic>? _dashboardData;
  String? _errorMessage;
  StreamSubscription<Map<String, dynamic>>? _incomingOrderSub;
  StreamSubscription<Map<String, dynamic>>? _bookingTakenSub;
  StreamSubscription<ServiceStatus>? _serviceStatusSub;
  LocationStatus? _locationStatus;
  String? _currentIncomingOrderId;
  bool _isIncomingModalShowing = false;
  Timer? _locationHeartbeatTimer;
  Timer? _waitingTickerTimer;
  DateTime? _localArrivedAt;
  bool _showBookingAmount = true;
  int _defaultFreeLoadingMin = 15;
  double _defaultWaitingChargePerMin = 2.0;
  bool _goHomeMode = false;
  bool _togglingGoHome = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 0.95, end: 1.05).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    // Listen to device GPS toggle events in real-time
    _serviceStatusSub = ref
        .read(locationServiceProvider)
        .getServiceStatusStream()
        .listen(_onServiceStatusChanged);

    // Wire notification action clicks from lock screen / Heads-Up popup
    _alertService = ref.read(driverAlertServiceProvider);
    _alertService.setActionCallback((bookingId, accepted) {
      if (!mounted) return;
      if (accepted) {
        if (_isIncomingModalShowing) {
          Navigator.of(context, rootNavigator: true).pop(true);
        } else {
          _executeTripStep(bookingId, 'accept', 0, '');
        }
      } else {
        if (_isIncomingModalShowing) {
          Navigator.of(context, rootNavigator: true).pop(false);
        }
      }
    });

    _fetchDriverSettings();
    _fetchDashboard();
  }

  Future<void> _fetchDriverSettings() async {
    try {
      final res = await ref.read(apiClientProvider).get('/api/v1/app-config/driver-settings');
      if (!mounted || res is! Map) return;
      setState(() {
        if (res['showBookingAmountToDriver'] is bool) {
          _showBookingAmount = res['showBookingAmountToDriver'] as bool;
        }
        if (res['defaultFreeLoadingMinutes'] is num) {
          _defaultFreeLoadingMin = (res['defaultFreeLoadingMinutes'] as num).toInt();
        }
        if (res['defaultWaitingChargePerMin'] is num) {
          _defaultWaitingChargePerMin = (res['defaultWaitingChargePerMin'] as num).toDouble();
        }
      });
    } catch (_) {
      // Keep defaults on transient network error
    }
  }

  void _ensureWaitingTicker(bool active) {
    if (active) {
      _waitingTickerTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _waitingTickerTimer?.cancel();
      _waitingTickerTimer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _alertService.stopAlert();
    _locationHeartbeatTimer?.cancel();
    _waitingTickerTimer?.cancel();
    _serviceStatusSub?.cancel();
    _incomingOrderSub?.cancel();
    _bookingTakenSub?.cancel();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _verifyLocationState();
        }
      });
    }
  }

  Future<void> _verifyLocationState() async {
    if (!mounted) return;
    try {
      final locService = ref.read(locationServiceProvider);
      final locStatus = await locService.checkStatus();
      if (!mounted) return;
      setState(() {
        _locationStatus = locStatus;
      });

      if (_isOnline && !locStatus.isGranted) {
        await _forceGoOfflineDueToLocation(
          !locStatus.isServiceEnabled
              ? 'Device GPS is turned OFF. You have been placed OFFLINE.'
              : 'Location permission is required. You have been placed OFFLINE.',
        );
      }
    } catch (e) {
      debugPrint('[HomeScreen] _verifyLocationState error: $e');
    }
  }

  void _onServiceStatusChanged(ServiceStatus serviceStatus) {
    final isEnabled = serviceStatus == ServiceStatus.enabled;
    if (!mounted) return;
    _verifyLocationState();
    if (!isEnabled && _isOnline) {
      _forceGoOfflineDueToLocation(
        'Device GPS was turned OFF. You have been placed OFFLINE.',
      );
    }
  }

  Future<void> _forceGoOfflineDueToLocation(String reason) async {
    if (!_isOnline) return;
    setState(() {
      _isOnline = false;
    });
    ref.read(locationServiceProvider).stopTracking();
    _tearDownSocket();

    // Notify backend to remove driver from online matching
    await ref.read(driverRepositoryProvider).goOffline();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.location_off_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(reason)),
          ],
        ),
        backgroundColor: RaftarColors.error,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _fetchDashboard() async {
    unawaited(_fetchDriverSettings());
    setState(() {
      _isLoadingDashboard = true;
      _errorMessage = null;
    });

    final result = await ref.read(driverRepositoryProvider).getDashboard();

    if (!mounted) return;

    result.match(
      (failure) {
        setState(() {
          _isLoadingDashboard = false;
          _errorMessage = failure.message;
        });
      },
      (data) async {
        final driver = data['driver'] as Map<String, dynamic>?;
        final status = driver?['status'] as String? ?? 'OFFLINE';
        final serverIsOnline = status == 'ONLINE';

        // Reconcile with device hardware GPS & permission state
        final locService = ref.read(locationServiceProvider);
        final locStatus = await locService.checkStatus();
        if (!mounted) return;

        bool effectiveOnline = serverIsOnline;
        if (serverIsOnline && !locStatus.isGranted) {
          // Server had driver online, but device GPS is OFF or permission missing!
          // Enforce OFFLINE state both locally and in backend
          effectiveOnline = false;
          await ref.read(driverRepositoryProvider).goOffline();
        }

        setState(() {
          _dashboardData = data;
          _isOnline = effectiveOnline;
          _goHomeMode = driver?['goHomeModeEnabled'] == true;
          _locationStatus = locStatus;
          _isLoadingDashboard = false;
        });
        if (effectiveOnline) {
          _startLocationTracking();
          _setupSocket();
        } else {
          ref.read(locationServiceProvider).stopTracking();
          _tearDownSocket();
        }
      },
    );
  }

  Future<void> _toggleAvailability() async {
    if (_isTogglingStatus) return;

    final targetOnline = !_isOnline;

    if (targetOnline) {
      // Location is MANDATORY to go online
      final locationService = ref.read(locationServiceProvider);
      var status = await locationService.checkStatus();

      if (!status.isServiceEnabled) {
        if (!mounted) return;
        setState(() => _locationStatus = status);
        _showMandatoryLocationDialog(status);
        return;
      }

      if (!status.isPermissionGranted) {
        status = await locationService.requestPermission();
        if (!mounted) return;
        setState(() => _locationStatus = status);
        if (!status.isGranted) {
          _showMandatoryLocationDialog(status);
          return;
        }
      }

      // Acquire real GPS position BEFORE taking driver online
      final currentPosition = await locationService.getCurrentPosition();
      if (currentPosition == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Cannot go online: Device GPS signal is unavailable. Please ensure location is enabled and try again.',
            ),
            backgroundColor: RaftarColors.error,
          ),
        );
        return;
      }
    }

    setState(() => _isTogglingStatus = true);

    final driverRepo = ref.read(driverRepositoryProvider);
    final result = targetOnline
        ? await driverRepo.goOnline()
        : await driverRepo.goOffline();

    if (!mounted) return;
    setState(() => _isTogglingStatus = false);

    result.match(
      (failure) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(failure.message),
            backgroundColor: RaftarColors.error,
          ),
        );
      },
      (_) {
        setState(() => _isOnline = targetOnline);
        if (targetOnline) {
          _startLocationTracking();
          _setupSocket();
        } else {
          ref.read(locationServiceProvider).stopTracking();
          _tearDownSocket();
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              targetOnline
                  ? 'You are now ONLINE and ready for orders'
                  : 'You are now OFFLINE',
            ),
            backgroundColor:
                targetOnline ? RaftarColors.success : RaftarColors.textSecondary,
            duration: const Duration(seconds: 2),
          ),
        );
        _fetchDashboard();
      },
    );
  }

  void _setupSocket() {
    final socket = ref.read(socketServiceProvider);
    socket.connect(token: ref.read(apiClientProvider).authToken);
    socket.setDriverOnline();

    _incomingOrderSub?.cancel();
    _incomingOrderSub = socket.watchIncomingOrders().listen((order) {
      if (!mounted) return;
      final activeBooking = _dashboardData?['activeBooking'];
      if (_isOnline && activeBooking == null) {
        // Trigger loud Rapido-style alert chime & high-priority Heads-Up Notification
        ref.read(driverAlertServiceProvider).triggerIncomingOrderAlert(
          order: order,
          onAction: (bookingId, accepted) {
            if (!mounted) return;
            if (_isIncomingModalShowing) {
              _isIncomingModalShowing = false;
              _currentIncomingOrderId = null;
              try {
                Navigator.of(context, rootNavigator: true).pop(accepted);
              } catch (_) {}
            }
            if (accepted) {
              final fare = order['estimatedFare'] ?? order['finalFare'] ?? 0;
              final bookingNumber = order['bookingNumber'] as String? ?? '';
              _executeTripStep(bookingId, 'accept', fare, bookingNumber);
            }
          },
        );

        if (!_isIncomingModalShowing) {
          _showIncomingOrderModal(order);
        }
      }
    });

    _bookingTakenSub?.cancel();
    _bookingTakenSub = socket.watchBookingTaken().listen((taken) {
      if (!mounted) return;
      ref.read(driverAlertServiceProvider).stopAlert();
      final takenBookingId = taken['bookingId'];
      if (_isIncomingModalShowing && _currentIncomingOrderId == takenBookingId) {
        _isIncomingModalShowing = false;
        _currentIncomingOrderId = null;
        Navigator.of(context, rootNavigator: true).pop(false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Order accepted by another driver.'),
            backgroundColor: RaftarColors.textSecondary,
            duration: Duration(seconds: 3),
          ),
        );
      }
    });
  }

  void _tearDownSocket() {
    ref.read(driverAlertServiceProvider).stopAlert();
    _locationHeartbeatTimer?.cancel();
    _locationHeartbeatTimer = null;
    _incomingOrderSub?.cancel();
    _incomingOrderSub = null;
    _bookingTakenSub?.cancel();
    _bookingTakenSub = null;
    ref.read(socketServiceProvider).setDriverOffline();
  }

  @override
  void deactivate() {
    _locationHeartbeatTimer?.cancel();
    _locationHeartbeatTimer = null;
    super.deactivate();
  }

  void _startLocationTracking() {
    _locationHeartbeatTimer?.cancel();
    final locService = ref.read(locationServiceProvider);
    final bookingRepo = ref.read(bookingRepositoryProvider);
    final socketService = ref.read(socketServiceProvider);

    locService.startTracking(
      onLocationUpdate: (position) {
        if (!mounted || !_isOnline) return;
        final activeBooking = _dashboardData?['activeBooking'] as Map<String, dynamic>?;
        final bookingId = activeBooking?['id'] as String?;
        // HTTP update fallback
        bookingRepo.updateDriverLocation(
          latitude: position.latitude,
          longitude: position.longitude,
          heading: position.heading,
          speed: position.speed,
          bookingId: bookingId,
        );
        // WebSocket real-time update with accuracy
        socketService.sendDriverLocation(
          latitude: position.latitude,
          longitude: position.longitude,
          heading: position.heading,
          speed: position.speed,
          accuracyMeters: position.accuracy,
          bookingId: bookingId,
        );
      },
      onError: (err) {
        debugPrint('Location stream error: $err');
        _forceGoOfflineDueToLocation('Location signal lost or GPS turned off. You are now OFFLINE.');
      },
    );

    // Periodic heartbeat every 30s to keep driver location fresh in Redis even when stationary
    _locationHeartbeatTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (!_isOnline || !mounted) {
        _locationHeartbeatTimer?.cancel();
        return;
      }
      final pos = await locService.getCurrentPosition();
      if (pos == null || !mounted || !_isOnline) return;
      final activeBooking = _dashboardData?['activeBooking'] as Map<String, dynamic>?;
      final bookingId = activeBooking?['id'] as String?;
      bookingRepo.updateDriverLocation(
        latitude: pos.latitude,
        longitude: pos.longitude,
        heading: pos.heading,
        speed: pos.speed,
        bookingId: bookingId,
      );
      socketService.sendDriverLocation(
        latitude: pos.latitude,
        longitude: pos.longitude,
        heading: pos.heading,
        speed: pos.speed,
        accuracyMeters: pos.accuracy,
        bookingId: bookingId,
      );
    });
  }

  void _showMandatoryLocationDialog(LocationStatus status) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.all(RaftarSpacing.lg),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: RaftarColors.primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.location_on_rounded,
                color: RaftarColors.primary,
                size: 52,
              ),
            ),
            const SizedBox(height: RaftarSpacing.md),
            Text(
              'Location Access Mandatory',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: RaftarColors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: RaftarSpacing.sm),
            Text(
              !status.isServiceEnabled
                  ? 'Your device GPS / Location service is turned OFF. Raftar Gaddi requires GPS to match you with nearby parcel deliveries and track routes.'
                  : 'Location permission is required so customers can track your vehicle on the live map during deliveries.',
              style: TextStyle(fontSize: 13, color: RaftarColors.textSecondary, height: 1.4),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: RaftarSpacing.xl),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: RaftarColors.primary,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                Navigator.of(dialogCtx).pop();
                final locService = ref.read(locationServiceProvider);
                if (!status.isServiceEnabled) {
                  await locService.openLocationSettings();
                } else if (status.isPermanentlyDenied) {
                  await locService.openAppSettings();
                } else {
                  final newStatus = await locService.requestPermission();
                  if (newStatus.isGranted && mounted) {
                    _toggleAvailability();
                  }
                }
              },
              child: Text(
                !status.isServiceEnabled
                    ? 'Turn ON Device GPS'
                    : (status.isPermanentlyDenied ? 'Open App Settings' : 'Allow Location Access'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: RaftarSpacing.xs),
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text('Cancel', style: TextStyle(color: RaftarColors.textSecondary)),
            ),
          ],
        ),
      ),
    );
  }

  double _cashDue(Map<String, dynamic> booking) {
    final fare = ((booking['finalFare'] ?? booking['estimatedFare'] ?? 0) as num).toDouble();
    final discount = ((booking['discountAmount'] ?? 0) as num).toDouble();
    return fare > discount ? fare - discount : 0;
  }

  Future<void> _executeTripStep(
    String bookingId,
    String action,
    dynamic fare,
    String bookingNumber, {
    String? otp,
    String? cancelReason,
  }) async {
    if (_isPerformingOrderAction) return;
    setState(() => _isPerformingOrderAction = true);

    final bookingRepo = ref.read(bookingRepositoryProvider);
    Result<void> result;

    switch (action) {
      case 'accept':
        result = await bookingRepo.acceptBooking(bookingId);
        break;
      case 'arrived':
        _localArrivedAt = DateTime.now();
        result = await bookingRepo.driverArrived(bookingId);
        break;
      case 'start':
        result = await bookingRepo.startTrip(bookingId, otp: otp);
        break;
      case 'complete':
        // Camera only, so an old picture from the gallery cannot stand in as proof.
        XFile? photo;
        try {
          photo = await ImagePicker().pickImage(
            source: ImageSource.camera,
            maxWidth: 1600,
            maxHeight: 1600,
            imageQuality: 80,
          );
        } catch (e) {
          debugPrint('Could not open the camera: $e');
        }
        if (!mounted) return;
        if (photo == null) {
          setState(() => _isPerformingOrderAction = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Take a photo of the delivery to complete the trip.')),
          );
          return;
        }
        final uploaded = await bookingRepo.uploadDeliveryProof(bookingId, photo.path);
        result = uploaded;
        if (uploaded.isRight()) {
          result = await bookingRepo.completeTrip(bookingId, 8.5, 25);
        }
        break;
      case 'cancel':
        result = await bookingRepo.cancelBooking(
          bookingId,
          reason: cancelReason ?? 'Customer no-show after waiting time',
        );
        break;
      default:
        setState(() => _isPerformingOrderAction = false);
        return;
    }

    if (!mounted) return;
    setState(() => _isPerformingOrderAction = false);

    result.match(
      (failure) {
        final msg = failure.message.toLowerCase();
        if (msg.contains('already accepted') || msg.contains('conflict')) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('This ride was already accepted by another driver.'),
              backgroundColor: RaftarColors.textSecondary,
              duration: Duration(seconds: 4),
            ),
          );
          _fetchDashboard();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Action failed: ${failure.message}'),
              backgroundColor: RaftarColors.error,
            ),
          );
        }
      },
      (_) {
        if (action == 'complete') {
          _localArrivedAt = null;
          _ensureWaitingTicker(false);
          _showCashToCollect(bookingId, bookingNumber);
        } else if (action == 'cancel') {
          _localArrivedAt = null;
          _ensureWaitingTicker(false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Trip cancelled after free waiting time.'),
              backgroundColor: RaftarColors.textSecondary,
            ),
          );
          _fetchDashboard();
        } else {
          _fetchDashboard();
        }
      },
    );
  }

  Future<String?> _promptStartTripOtp(BuildContext context) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: RaftarColors.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.security_rounded, color: RaftarColors.primary, size: 24),
            ),
            const SizedBox(width: 12),
            const Text('Start Trip OTP', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter customer\'s 4-digit verification code to confirm handover:',
              style: TextStyle(fontSize: 13, color: RaftarColors.textSecondary),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              maxLength: 4,
              autofocus: true,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, letterSpacing: 8),
              decoration: InputDecoration(
                hintText: '••••',
                counterText: '',
                filled: true,
                fillColor: RaftarColors.surfaceMuted,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: RaftarColors.primary),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(null),
            child: Text('Cancel', style: TextStyle(color: RaftarColors.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: RaftarColors.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () {
              final text = controller.text.trim();
              if (text.length == 4) {
                Navigator.of(dialogCtx).pop(text);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Please enter a valid 4-digit OTP')),
                );
              }
            },
            child: const Text('Verify & Start Trip'),
          ),
        ],
      ),
    );
  }

  void _showIncomingOrderModal(Map<String, dynamic> order) {
    final bookingId = (order['bookingId'] ?? order['id'] ?? '').toString();
    _currentIncomingOrderId = bookingId;
    _isIncomingModalShowing = true;

    showModalBottomSheet<bool>(
      context: context,
      // The notification and "order taken" handlers close it through the root
      // navigator. Opened on the tab's navigator, that pop removed the whole app.
      useRootNavigator: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _IncomingOrderModal(order: order),
    ).then((accepted) {
      ref.read(driverAlertServiceProvider).stopAlert();
      _isIncomingModalShowing = false;
      _currentIncomingOrderId = null;
      if (accepted == true) {
        final fare = order['estimatedFare'] ?? order['finalFare'] ?? 0;
        final bookingNumber = order['bookingNumber'] as String? ?? '';
        _executeTripStep(bookingId, 'accept', fare, bookingNumber);
      }
    });
  }

  /// Reads the settled booking: waiting charges and discounts change what is owed.
  Future<void> _showCashToCollect(String bookingId, String bookingNumber) async {
    Map<String, dynamic>? booking;
    try {
      final res = await ref.read(apiClientProvider).get('/api/v1/bookings/$bookingId');
      booking = Map<String, dynamic>.from((res['data'] ?? res) as Map);
    } catch (_) {
      // Shown without an amount rather than with a guessed one.
    }
    if (!mounted) return;
    _showTripCompletionDialog(
      cash: booking == null ? null : _cashDue(booking),
      discount: ((booking?['discountAmount'] ?? 0) as num).toDouble(),
      bookingNumber: bookingNumber,
    );
  }

  void _showTripCompletionDialog({
    required double? cash,
    required double discount,
    required String bookingNumber,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.all(RaftarSpacing.lg),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: RaftarColors.success.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                color: RaftarColors.success,
                size: 56,
              ),
            ),
            const SizedBox(height: RaftarSpacing.md),
            Text(
              'Trip Completed! 🎉',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: RaftarColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Order $bookingNumber delivered successfully',
              style: TextStyle(fontSize: 12, color: RaftarColors.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: RaftarSpacing.lg),
            Container(
              padding: const EdgeInsets.all(RaftarSpacing.md),
              decoration: BoxDecoration(
                color: RaftarColors.surfaceMuted,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: RaftarColors.border),
              ),
              child: Column(
                children: [
                  Text(
                    'Collect from customer',
                    style: TextStyle(fontSize: 12, color: RaftarColors.textSecondary),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    cash == null ? 'See trip details' : '₹${cash.toStringAsFixed(0)}',
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: RaftarColors.success,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    discount > 0
                        ? 'Promo ₹${discount.toStringAsFixed(0)} added to your Raftar Wallet'
                        : 'Cash trip: commission is taken from your wallet',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: RaftarColors.primary),
                  ),
                ],
              ),
            ),
            const SizedBox(height: RaftarSpacing.lg),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: RaftarColors.primary,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                _fetchDashboard();
              },
              child: const Text(
                'Ready for Next Order',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final driver = _dashboardData?['driver'] as Map<String, dynamic>?;
    final vehicle = driver?['vehicle'] as Map<String, dynamic>?;
    final vehicleType = vehicle?['vehicleType'] as Map<String, dynamic>?;
    final today = _dashboardData?['today'] as Map<String, dynamic>?;
    final wallet = _dashboardData?['wallet'] as Map<String, dynamic>?;
    final activeBooking = _dashboardData?['activeBooking'] as Map<String, dynamic>?;

    final driverName = driver?['aadhaarName'] ??
        driver?['user']?['name'] ??
        ((session.user?.fullName != null && session.user!.fullName.isNotEmpty && session.user!.fullName != 'Partner')
            ? session.user!.fullName
            : 'Rohit Kumar');

    final is2Wheeler = (vehicleType?['name'] as String?)?.contains('2-Wheeler') ?? false;

    return Scaffold(
      backgroundColor: RaftarColors.background,
      drawer: _buildDriverDrawer(driverName, driver, vehicle),
      appBar: AppBar(
        backgroundColor: RaftarColors.background,
        foregroundColor: RaftarColors.textPrimary,
        elevation: 0,
        leading: Builder(
          builder: (context) => IconButton(
            icon: Icon(Icons.menu_rounded, color: RaftarColors.textPrimary),
            tooltip: 'Driver Menu',
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            Stack(
              children: [
                CircleAvatar(
                  radius: 19,
                  backgroundColor: RaftarColors.surface,
                  child: Text(
                    driverName.isNotEmpty ? driverName[0].toUpperCase() : 'P',
                    style: const TextStyle(
                      color: RaftarColors.primary,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _isOnline ? RaftarColors.primary : RaftarColors.textSecondary,
                      shape: BoxShape.circle,
                      border: Border.all(color: RaftarColors.white, width: 2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Hello, $driverName!',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: RaftarColors.textPrimary,
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.star_rounded, size: 14, color: RaftarColors.warning),
                      const SizedBox(width: 2),
                      Text(
                        _ratingLabel(driver),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: RaftarColors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _isOnline ? '• Online' : '• Offline',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _isOnline ? RaftarColors.primary : RaftarColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          Transform.scale(
            scale: 0.8,
            child: Switch(
              value: _isOnline,
              activeThumbColor: RaftarColors.primary,
              activeTrackColor: RaftarColors.primary.withValues(alpha: 0.35),
              inactiveThumbColor: RaftarColors.textSecondary,
              inactiveTrackColor: RaftarColors.border,
              onChanged: _isTogglingStatus ? null : (_) => _toggleAvailability(),
            ),
          ),
          IconButton(
            icon: Icon(Icons.notifications_none_rounded, color: RaftarColors.textPrimary),
            tooltip: 'Alerts',
            onPressed: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Driver alerts active')),
              );
            },
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: RaftarColors.textPrimary),
            onSelected: (value) {
              if (value == 'refresh') {
                _fetchDashboard();
              } else if (value == 'profile') {
                context.go(Routes.profile);
              } else if (value == 'logout') {
                ref.read(sessionControllerProvider.notifier).signOut();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'refresh',
                child: Row(
                  children: [
                    Icon(Icons.refresh, size: 20, color: RaftarColors.textPrimary),
                    SizedBox(width: 8),
                    Text('Refresh Dashboard'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'profile',
                child: Row(
                  children: [
                    Icon(Icons.person_outline, size: 20, color: RaftarColors.textPrimary),
                    SizedBox(width: 8),
                    Text('Driver Profile'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'logout',
                child: Row(
                  children: [
                    Icon(Icons.logout, size: 20, color: RaftarColors.error),
                    SizedBox(width: 8),
                    Text('Logout', style: TextStyle(color: RaftarColors.error)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: _isLoadingDashboard && _dashboardData == null
          ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: RaftarSpacing.md),
                  Text('Loading dashboard...'),
                ],
              ),
            )
          : _errorMessage != null && _dashboardData == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(RaftarSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.cloud_off_rounded, size: 48, color: RaftarColors.textTertiary),
                        const SizedBox(height: RaftarSpacing.md),
                        Text(
                          _errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: RaftarColors.textSecondary),
                        ),
                        const SizedBox(height: RaftarSpacing.lg),
                        ElevatedButton.icon(
                          onPressed: _fetchDashboard,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : SafeArea(
                  top: false,
                  child: RefreshIndicator(
                    onRefresh: _fetchDashboard,
                    child: SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(
                        RaftarSpacing.md,
                        RaftarSpacing.md,
                        RaftarSpacing.md,
                        RaftarSpacing.xxl,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Vehicle & KYC Status Banner
                          _buildVehicleKycBanner(
                            vehicle: vehicle,
                            vehicleType: vehicleType,
                            is2Wheeler: is2Wheeler,
                            kycStatus: driver?['kycStatus'] ?? 'PENDING',
                          ),
                          const SizedBox(height: RaftarSpacing.md),

                          // Location / GPS Warning Banner
                          _buildLocationWarningBanner(),

                          // Hero Availability Toggle (Online / Offline)
                          _buildAvailabilityCard(),
                          const SizedBox(height: RaftarSpacing.md),

                          // Today's Performance Metrics
                          _buildEarningsCard(
                            todayEarnings: (today?['earnings'] ?? 0).toDouble(),
                            tripsCount: today?['tripsCount'] ?? 0,
                            rating: (driver?['avgRating'] ?? 0).toDouble(),
                            walletBalance: (wallet?['balance'] ?? 0).toDouble(),
                          ),
                          const SizedBox(height: RaftarSpacing.md),

                          // Live Order / Status Section
                          if (activeBooking != null)
                            _buildActiveOrderCard(activeBooking)
                          else
                            _buildEmptyOrderState(),

                          const SizedBox(height: RaftarSpacing.md),

                          // Quick Actions Grid
                          _buildQuickActionsGrid(),
                          const SizedBox(height: RaftarSpacing.xxl),
                        ],
                      ),
                    ),
                  ),
                ),
    );
  }

  Widget _buildVehicleKycBanner({
    required Map<String, dynamic>? vehicle,
    required Map<String, dynamic>? vehicleType,
    required bool is2Wheeler,
    required String kycStatus,
  }) {
    final regNo = vehicle?['registrationNumber'] ?? 'DL--';
    final model = vehicle?['model'] as String?;
    final typeName = vehicleType?['name'] ?? (is2Wheeler ? '2-Wheeler' : 'Commercial Vehicle');
    final isKycApproved = kycStatus == 'VERIFIED' || kycStatus == 'APPROVED';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: RaftarSpacing.md, vertical: RaftarSpacing.sm),
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: RaftarColors.border),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: RaftarColors.background,
            child: Icon(
              is2Wheeler ? Icons.two_wheeler_rounded : Icons.local_shipping_outlined,
              color: is2Wheeler ? RaftarColors.primary : RaftarColors.warning,
              size: 22,
            ),
          ),
          const SizedBox(width: RaftarSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      regNo,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: RaftarColors.textPrimary),
                    ),
                  ],
                ),
                Text(
                  model == null || model == typeName ? '$typeName' : '$model • $typeName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary.withValues(alpha: 0.7)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => context.push(Routes.documents),
            child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: isKycApproved ? RaftarColors.primary.withValues(alpha: 0.15) : RaftarColors.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isKycApproved ? RaftarColors.primary.withValues(alpha: 0.4) : RaftarColors.warning,
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isKycApproved ? Icons.verified : Icons.hourglass_top_rounded,
                  size: 13,
                  color: isKycApproved ? RaftarColors.primary : RaftarColors.warning,
                ),
                const SizedBox(width: 4),
                Text(
                  isKycApproved ? 'Verified' : 'Upload documents',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: isKycApproved ? RaftarColors.primary : RaftarColors.warning,
                  ),
                ),
              ],
            ),
          ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocationWarningBanner() {
    if (_locationStatus == null || _locationStatus!.isGranted) {
      return const SizedBox.shrink();
    }

    final isGpsOff = !_locationStatus!.isServiceEnabled;
    final isPermDenied = !_locationStatus!.isPermissionGranted;

    return Container(
      margin: const EdgeInsets.only(bottom: RaftarSpacing.md),
      padding: const EdgeInsets.all(RaftarSpacing.md),
      decoration: BoxDecoration(
        color: RaftarColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: RaftarColors.warning, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: RaftarColors.warning.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.location_off_rounded,
                  color: RaftarColors.warning,
                  size: 22,
                ),
              ),
              const SizedBox(width: RaftarSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isGpsOff
                          ? 'Device GPS is Turned OFF'
                          : 'Location Permission Required',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: RaftarColors.error,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isGpsOff
                          ? 'Turn on device location (GPS) in settings so you can go online and receive nearby orders.'
                          : 'Location access is required so customers can track your delivery on the map.',
                      style: TextStyle(
                        fontSize: 12,
                        color: RaftarColors.textPrimary,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.sm),
          Align(
            alignment: Alignment.centerRight,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: RaftarColors.warning,
                foregroundColor: RaftarColors.textPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              icon: Icon(
                isGpsOff ? Icons.gps_fixed_rounded : Icons.security_rounded,
                size: 16,
              ),
              label: Text(
                isGpsOff ? 'Turn ON GPS' : (isPermDenied ? 'Grant Permission' : 'Enable'),
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
              onPressed: () async {
                final locService = ref.read(locationServiceProvider);
                if (isGpsOff) {
                  await locService.openLocationSettings();
                } else if (_locationStatus!.isPermanentlyDenied) {
                  await locService.openAppSettings();
                } else {
                  final newStatus = await locService.requestPermission();
                  if (mounted) {
                    setState(() => _locationStatus = newStatus);
                  }
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvailabilityCard() {
    final hasLocationIssue = _locationStatus != null && !_locationStatus!.isGranted;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _isOnline
              ? [RaftarColors.textPrimary, RaftarColors.textPrimary]
              : (hasLocationIssue
                  ? [RaftarColors.textPrimary, RaftarColors.textPrimary]
                  : [RaftarColors.navy, RaftarColors.navyBorder]),
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: (_isOnline
                    ? RaftarColors.success
                    : (hasLocationIssue ? RaftarColors.textPrimary : RaftarColors.white))
                .withValues(alpha: 0.25),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(RaftarSpacing.lg),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    ScaleTransition(
                      scale: _isOnline ? _pulseAnimation : const AlwaysStoppedAnimation(1.0),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: _isOnline
                              ? RaftarColors.primary
                              : (hasLocationIssue
                                  ? RaftarColors.warning
                                  : Colors.white.withValues(alpha: 0.15)),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _isOnline
                              ? Icons.radar_rounded
                              : (hasLocationIssue
                                  ? Icons.location_off_rounded
                                  : Icons.power_settings_new_rounded),
                          color: Colors.white,
                          size: 26,
                        ),
                      ),
                    ),
                    const SizedBox(width: RaftarSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _isOnline
                                ? 'YOU ARE ONLINE'
                                : (hasLocationIssue ? 'LOCATION IS OFF' : 'YOU ARE OFFLINE'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                          Text(
                            _isOnline
                                ? 'Searching for delivery orders nearby...'
                                : (hasLocationIssue
                                    ? 'GPS required to take orders'
                                    : 'Go online to receive bookings'),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.8),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (_isTogglingStatus)
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                )
              else
                Switch(
                  value: _isOnline,
                  activeThumbColor: RaftarColors.primary,
                  activeTrackColor: RaftarColors.textPrimary,
                  inactiveThumbColor: RaftarColors.textSecondary,
                  inactiveTrackColor: Colors.white24,
                  onChanged: (_) => _toggleAvailability(),
                ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.md),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _isOnline
                  ? Colors.white.withValues(alpha: 0.18)
                  : (hasLocationIssue ? RaftarColors.warning : RaftarColors.primary),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(44),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
            onPressed: _isTogglingStatus ? null : _toggleAvailability,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  _isOnline
                      ? Icons.pause_circle_outline
                      : (hasLocationIssue ? Icons.gps_fixed_rounded : Icons.play_circle_fill),
                  size: 20,
                ),
                const SizedBox(width: 8),
                Text(
                  _isOnline
                      ? 'GO OFFLINE'
                      : (hasLocationIssue ? 'ENABLE GPS & GO ONLINE' : 'GO ONLINE TO EARN'),
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
              ],
            ),
          ),
          const SizedBox(height: RaftarSpacing.sm),
          _buildGoHomeBanner(),
        ],
      ),
    );
  }

  Future<void> _toggleGoHomeMode(bool enabled) async {
    setState(() => _togglingGoHome = true);
    try {
      await ref.read(apiClientProvider).patch(
        '/api/v1/drivers/me/go-home-mode',
        body: {'enabled': enabled},
      );
      if (!mounted) return;
      setState(() {
        _goHomeMode = enabled;
        _togglingGoHome = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            enabled
                ? 'Go Home mode ON — prioritizing trips towards your home.'
                : 'Go Home mode OFF.',
          ),
          backgroundColor: RaftarColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _togglingGoHome = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'),
          backgroundColor: RaftarColors.error,
        ),
      );
    }
  }

  Widget _buildGoHomeBanner() {
    final homeAddress = (_dashboardData?['driver']?['homeAddress'] ?? '').toString();
    final hasHome = homeAddress.isNotEmpty;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: _goHomeMode
            ? RaftarColors.primary.withValues(alpha: 0.14)
            : RaftarColors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _goHomeMode ? RaftarColors.primary : RaftarColors.white.withValues(alpha: 0.24),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.home_rounded,
            size: 18,
            color: _goHomeMode ? RaftarColors.primary : RaftarColors.white.withValues(alpha: 0.7),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Go Home Mode',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: RaftarColors.white,
                  ),
                ),
                Text(
                  hasHome ? homeAddress : 'Set Home Location in Profile',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: RaftarColors.white.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
          if (!hasHome)
            TextButton(
              onPressed: () => context.go(Routes.profile),
              child: const Text('Set', style: TextStyle(color: RaftarColors.primary)),
            )
          else
            Switch(
              value: _goHomeMode,
              activeThumbColor: RaftarColors.primary,
              onChanged: _togglingGoHome ? null : _toggleGoHomeMode,
            ),
        ],
      ),
    );
  }

  Widget _buildEarningsCard({
    required double todayEarnings,
    required int tripsCount,
    required double rating,
    required double walletBalance,
  }) {
    return Column(
      children: [
        // Two side-by-side cards matching Image 1
        Row(
          children: [
            // Left Card: Today's Earnings
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(RaftarSpacing.md),
                decoration: BoxDecoration(
                  color: RaftarColors.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: RaftarColors.border),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          "Today's Earnings",
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: RaftarColors.textPrimary.withValues(alpha: 0.75),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: RaftarColors.primary.withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.currency_rupee_rounded, size: 14, color: RaftarColors.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '₹${todayEarnings.toStringAsFixed(0)}',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: RaftarColors.textPrimary,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: RaftarSpacing.md),
            // Right Card: Completed Trips
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(RaftarSpacing.md),
                decoration: BoxDecoration(
                  color: RaftarColors.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: RaftarColors.border),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Completed Trips',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: RaftarColors.textPrimary.withValues(alpha: 0.75),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            color: RaftarColors.primary.withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.local_shipping_outlined, size: 14, color: RaftarColors.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '$tripsCount Trips',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: RaftarColors.textPrimary,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: RaftarSpacing.sm),
        // Mini stats bar: Wallet Balance, Rating
        Container(
          padding: const EdgeInsets.symmetric(horizontal: RaftarSpacing.md, vertical: 10),
          decoration: BoxDecoration(
            color: RaftarColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: RaftarColors.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _buildMiniMetric(
                label: 'Wallet Balance',
                value: '₹${walletBalance.toStringAsFixed(0)}',
                icon: Icons.account_balance_wallet_outlined,
                color: RaftarColors.primary,
                onTap: () => context.go(Routes.wallet),
              ),
              Container(width: 1, height: 26, color: RaftarColors.border),
              _buildMiniMetric(
                label: 'Rating',
                value: rating > 0 ? '${rating.toStringAsFixed(1)} ★' : 'New',
                icon: Icons.star_rounded,
                color: RaftarColors.warning,
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _ratingLabel(Map<String, dynamic>? driver) {
    final rating = (driver?['avgRating'] as num?) ?? 0;
    return rating > 0 ? '${rating.toStringAsFixed(1)} ★' : 'New partner';
  }

  Widget _buildMiniMetric({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    VoidCallback? onTap,
  }) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: RaftarColors.textPrimary,
              ),
            ),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                color: RaftarColors.textPrimary.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ],
    );

    if (onTap != null) {
      return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(6), child: content);
    }
    return content;
  }

  Widget _buildDriverDrawer(String driverName, Map<String, dynamic>? driver, Map<String, dynamic>? vehicle) {
    return Drawer(
      backgroundColor: RaftarColors.background,
      child: SafeArea(
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(RaftarSpacing.lg),
              decoration: BoxDecoration(
                color: RaftarColors.surface,
                border: Border(bottom: BorderSide(color: RaftarColors.border)),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: RaftarColors.background,
                    child: Text(
                      driverName.isNotEmpty ? driverName[0].toUpperCase() : 'R',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: RaftarColors.primary),
                    ),
                  ),
                  const SizedBox(width: RaftarSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          driverName,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: RaftarColors.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            const Icon(Icons.star_rounded, size: 14, color: RaftarColors.warning),
                            const SizedBox(width: 3),
                            Text(
                              _ratingLabel(driver),
                              style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary.withValues(alpha: 0.8)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.home_rounded, color: RaftarColors.primary),
              title: Text('Home Dashboard', style: TextStyle(color: RaftarColors.textPrimary)),
              onTap: () => Navigator.of(context).pop(),
            ),
            ListTile(
              leading: Icon(Icons.history_rounded, color: RaftarColors.textSecondary),
              title: Text('My Trips', style: TextStyle(color: RaftarColors.textPrimary)),
              onTap: () {
                Navigator.of(context).pop();
                context.go(Routes.trips);
              },
            ),
            ListTile(
              leading: Icon(Icons.account_balance_wallet_outlined, color: RaftarColors.textSecondary),
              title: Text('Earnings & Wallet', style: TextStyle(color: RaftarColors.textPrimary)),
              onTap: () {
                Navigator.of(context).pop();
                context.go(Routes.wallet);
              },
            ),
            ListTile(
              leading: Icon(Icons.badge_outlined, color: RaftarColors.textSecondary),
              title: Text('Documents & KYC', style: TextStyle(color: RaftarColors.textPrimary)),
              onTap: () {
                Navigator.of(context).pop();
                context.push(Routes.documents);
              },
            ),
            ListTile(
              leading: Icon(Icons.support_agent_outlined, color: RaftarColors.textSecondary),
              title: Text('Driver Support', style: TextStyle(color: RaftarColors.textPrimary)),
              onTap: () {
                Navigator.of(context).pop();
                context.push(Routes.helpline);
              },
            ),
            const Spacer(),
            Divider(color: RaftarColors.border),
            ListTile(
              leading: const Icon(Icons.logout_rounded, color: RaftarColors.error),
              title: const Text('Log Out', style: TextStyle(color: RaftarColors.error)),
              onTap: () {
                Navigator.of(context).pop();
                ref.read(sessionControllerProvider.notifier).signOut();
              },
            ),
            const SizedBox(height: RaftarSpacing.md),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyOrderState() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: RaftarSpacing.xl, horizontal: RaftarSpacing.lg),
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      child: Column(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: _isOnline ? RaftarColors.primary.withValues(alpha: 0.15) : RaftarColors.background,
            child: Icon(
              _isOnline ? Icons.radar_rounded : Icons.bedtime_outlined,
              size: 28,
              color: _isOnline ? RaftarColors.primary : RaftarColors.textTertiary,
            ),
          ),
          const SizedBox(height: RaftarSpacing.md),
          Text(
            _isOnline ? 'Searching for Orders Nearby...' : 'You are currently Offline',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: RaftarColors.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            _isOnline
                ? 'Stay in high demand areas to receive requests faster.'
                : 'Turn on your availability switch above to start receiving delivery orders.',
            style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary.withValues(alpha: 0.7)),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildTripMap(Map<String, dynamic> booking) {
    double? read(String key) => (booking[key] as num?)?.toDouble();
    final pickupLat = read('pickupLat'), pickupLng = read('pickupLng');
    final dropLat = read('dropLat'), dropLng = read('dropLng');
    if (pickupLat == null || pickupLng == null || dropLat == null || dropLng == null) {
      return const [];
    }
    // Drive to the pickup until the trip starts, then to the drop.
    final toDrop = booking['status'] == 'TRIP_STARTED';
    return [
      TripMap(
        pickupLat: pickupLat,
        pickupLng: pickupLng,
        dropLat: dropLat,
        dropLng: dropLng,
      ),
      TextButton.icon(
        icon: const Icon(Icons.navigation_rounded, size: 18),
        label: Text(toDrop ? 'Navigate to drop' : 'Navigate to pickup'),
        onPressed: () async {
          final opened = await openDirections(
            toDrop ? dropLat : pickupLat,
            toDrop ? dropLng : pickupLng,
          );
          if (!opened && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not open Google Maps.')),
            );
          }
        },
      ),
    ];
  }

  Widget _buildActiveOrderCard(Map<String, dynamic> booking) {
    final bookingId = booking['id'] as String? ?? '';
    final bookingNumber = booking['bookingNumber'] ?? '';
    final status = booking['status'] as String? ?? 'REQUESTED';
    final rawFare = booking['finalFare'] ?? booking['estimatedFare'] ?? 0;
    final fare = rawFare;
    final pickup = (booking['pickupAddress'] != null && booking['pickupAddress'].toString().isNotEmpty && booking['pickupAddress'] != 'Pickup Location')
        ? booking['pickupAddress'].toString()
        : 'Address unavailable';
    final drop = (booking['dropAddress'] != null && booking['dropAddress'].toString().isNotEmpty && booking['dropAddress'] != 'Drop Location')
        ? booking['dropAddress'].toString()
        : 'Address unavailable';
    final packageDesc = booking['packageDescription'] ?? booking['packageType'] ?? 'Goods';
    final weight = booking['packageWeightKg'];
    final customer = booking['customer'] as Map<String, dynamic>?;
    final customerUser = customer?['user'] as Map<String, dynamic>?;
    final customerName = customerUser?['name'] ?? 'Customer';
    final rawPhone = customerUser?['phone']?.toString() ?? '';
    // 'g_…' is the server's placeholder for a Google account without a number.
    final customerPhone = rawPhone.startsWith('g_') ? '' : rawPhone;
    final distanceKm = booking['estimatedDistanceKm'] ?? '—';
    final durationMin = booking['estimatedDurationMin'] ?? '—';

    final isIncoming = status == 'REQUESTED';
    final isArrived = status == 'DRIVER_ARRIVED';
    _ensureWaitingTicker(isArrived);

    final freeLoadMin = (booking['freeLoadingMinutes'] as num?)?.toInt() ?? _defaultFreeLoadingMin;
    final waitRatePerMin = (booking['waitingChargePerMin'] as num?)?.toDouble() ?? _defaultWaitingChargePerMin;
    DateTime? arrivedAt;
    if (booking['driverArrivedAt'] != null) {
      arrivedAt = DateTime.tryParse(booking['driverArrivedAt'].toString());
    }
    arrivedAt ??= isArrived ? _localArrivedAt : null;

    int remainingWaitSec = freeLoadMin * 60;
    int overageMin = 0;
    if (isArrived && arrivedAt != null) {
      final elapsedSec = DateTime.now().difference(arrivedAt).inSeconds;
      remainingWaitSec = (freeLoadMin * 60 - elapsedSec).clamp(0, freeLoadMin * 60);
      if (elapsedSec > freeLoadMin * 60) {
        overageMin = (elapsedSec - freeLoadMin * 60) ~/ 60;
      }
    }
    final canDriverCancel = isArrived && arrivedAt != null && remainingWaitSec == 0;

    final fareNum = (fare is num) ? fare.toDouble() : double.tryParse(fare.toString()) ?? 0.0;
    final baseFare = (booking['baseFare'] as num?)?.toDouble();
    final distanceCharge = (booking['distanceCharge'] as num?)?.toDouble();
    // The toll is inside the fare and goes to the driver without commission.
    final toll = (booking['tollAmount'] as num?)?.toDouble() ?? 0;
    final commissionAmt = (fareNum - toll) * 0.15;
    final driverEarning = fareNum - commissionAmt;

    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isIncoming ? RaftarColors.warning : RaftarColors.primary,
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: (isIncoming ? RaftarColors.warning : RaftarColors.primary).withValues(alpha: 0.15),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(RaftarSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isIncoming) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              margin: const EdgeInsets.only(bottom: RaftarSpacing.sm),
              decoration: BoxDecoration(
                color: RaftarColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: RaftarColors.warning),
              ),
              child: const Row(
                children: [
                  Icon(Icons.notification_important_rounded, size: 18, color: RaftarColors.warning),
                  SizedBox(width: 8),
                  Text(
                    'NEW DELIVERY REQUEST',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: RaftarColors.warning,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isIncoming ? RaftarColors.warning.withValues(alpha: 0.12) : RaftarColors.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isIncoming ? RaftarColors.warning : RaftarColors.primary.withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  status == 'REQUESTED' ? 'NEW REQUEST' : 'ACTIVE TRIP',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: isIncoming ? RaftarColors.warning : RaftarColors.primary,
                  ),
                ),
              ),
              if (_showBookingAmount)
                Text(
                  '₹$fare',
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    color: RaftarColors.primary,
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: RaftarColors.surface.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Amount Hidden',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: RaftarColors.textPrimary.withValues(alpha: 0.7),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Order $bookingNumber',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: RaftarColors.textPrimary),
              ),
              Text(
                'Est. $distanceKm km • $durationMin min',
                style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary.withValues(alpha: 0.7)),
              ),
            ],
          ),
          Divider(height: RaftarSpacing.lg, color: RaftarColors.border),

          if (isArrived) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              margin: const EdgeInsets.only(bottom: RaftarSpacing.sm),
              decoration: BoxDecoration(
                color: remainingWaitSec > 0
                    ? RaftarColors.primary.withValues(alpha: 0.12)
                    : RaftarColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: remainingWaitSec > 0
                      ? RaftarColors.primary.withValues(alpha: 0.5)
                      : RaftarColors.warning,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.timer_rounded,
                    size: 18,
                    color: remainingWaitSec > 0 ? RaftarColors.primary : RaftarColors.warning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      remainingWaitSec > 0
                          ? 'Free Waiting Time: ${(remainingWaitSec ~/ 60).toString().padLeft(2, '0')}:${(remainingWaitSec % 60).toString().padLeft(2, '0')} remaining'
                          : 'Free waiting ended • Extra wait: $overageMin min (+₹${(overageMin * waitRatePerMin).toStringAsFixed(0)})',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: remainingWaitSec > 0 ? RaftarColors.primary : RaftarColors.warning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (((booking['discountAmount'] as num?) ?? 0) > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: RaftarSpacing.sm),
              child: Text(
                'Promo trip: collect ₹${_cashDue(booking).toStringAsFixed(0)} cash. '
                '₹${(booking['discountAmount'] as num).toStringAsFixed(0)} is added to your wallet.',
                style: const TextStyle(fontWeight: FontWeight.bold, color: RaftarColors.primary),
              ),
            ),

          if (_showBookingAmount) ...[
            Container(
              padding: const EdgeInsets.all(RaftarSpacing.sm),
              margin: const EdgeInsets.only(bottom: RaftarSpacing.sm),
              decoration: BoxDecoration(
                color: RaftarColors.background.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: RaftarColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Booking Amount Details',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: RaftarColors.textPrimary.withValues(alpha: 0.75),
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (baseFare != null) _buildAmountLine('Base Fare', baseFare),
                  if (distanceCharge != null) _buildAmountLine('Distance Charge', distanceCharge),
                  _buildAmountLine('Trip Fare', fareNum - toll),
                  if (toll > 0) _buildAmountLine('Toll (all yours)', toll),
                  _buildAmountLine('Platform Fee (15%)', -commissionAmt),
                  Divider(height: 10, color: RaftarColors.border),
                  _buildAmountLine('Your Net Earning', driverEarning, highlight: true),
                ],
              ),
            ),
          ],

          // Customer details tile
          Container(
            padding: const EdgeInsets.symmetric(horizontal: RaftarSpacing.sm, vertical: RaftarSpacing.xs),
            margin: const EdgeInsets.only(bottom: RaftarSpacing.sm),
            decoration: BoxDecoration(
              color: RaftarColors.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: RaftarColors.border),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: RaftarColors.surface,
                  child: Icon(Icons.person, size: 16, color: RaftarColors.primary),
                ),
                const SizedBox(width: RaftarSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        customerName,
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: RaftarColors.textPrimary),
                      ),
                      Text(
                        customerPhone.isEmpty ? 'No phone number' : customerPhone,
                        style: TextStyle(fontSize: 11, color: RaftarColors.textPrimary.withValues(alpha: 0.6)),
                      ),
                    ],
                  ),
                ),
                if (customerPhone.isNotEmpty) IconButton(
                  icon: const Icon(Icons.phone, color: RaftarColors.primary, size: 20),
                  tooltip: 'Call Customer',
                  onPressed: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Calling customer $customerPhone...')),
                    );
                  },
                ),
              ],
            ),
          ),

          ..._buildTripMap(booking),

          // Pickup Address (matching Image 1 with green icon)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: RaftarColors.primary.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.circle, size: 8, color: RaftarColors.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('PICKUP', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: RaftarColors.primary)),
                    Text(pickup, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaftarColors.textPrimary)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.sm),

          // Drop-off Address (matching Image 1 with red/orange pin)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: RaftarColors.error.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.location_on, size: 10, color: RaftarColors.error),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('DROP-OFF', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: RaftarColors.error)),
                    Text(drop, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaftarColors.textPrimary)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.md),

          // Package Info
          Container(
            padding: const EdgeInsets.all(RaftarSpacing.sm),
            decoration: BoxDecoration(
              color: RaftarColors.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: RaftarColors.border),
            ),
            child: Row(
              children: [
                const Icon(Icons.inventory_2_outlined, size: 16, color: RaftarColors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$packageDesc ${weight != null ? "($weight kg)" : ""}',
                    style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary.withValues(alpha: 0.9)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: RaftarSpacing.md),

          // Green Action Button based on status
          _buildOrderActionButton(
            bookingId: bookingId,
            bookingNumber: bookingNumber,
            status: status,
            fare: fare,
            canDriverCancel: canDriverCancel,
          ),
        ],
      ),
    );
  }

  Widget _buildAmountLine(String label, double amount, {bool highlight = false}) {
    final formatted = amount < 0
        ? '-₹${amount.abs().toStringAsFixed(0)}'
        : '₹${amount.toStringAsFixed(0)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: highlight ? 12 : 11,
              fontWeight: highlight ? FontWeight.bold : FontWeight.normal,
              color: highlight ? RaftarColors.textPrimary : RaftarColors.textPrimary.withValues(alpha: 0.7),
            ),
          ),
          Text(
            formatted,
            style: TextStyle(
              fontSize: highlight ? 13 : 11,
              fontWeight: highlight ? FontWeight.bold : FontWeight.w600,
              color: highlight ? RaftarColors.primary : RaftarColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Future<String?> _promptCancelReason(BuildContext context) async {
    const reasons = [
      'Customer not reachable / no-show',
      'Goods not ready after waiting time',
      'Unsafe or inaccessible loading area',
    ];
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Trip'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: reasons
              .map(
                (r) => ListTile(
                  title: Text(r, style: const TextStyle(fontSize: 14)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.pop(ctx, r),
                ),
              )
              .toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Keep Trip'),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderActionButton({
    required String bookingId,
    required String bookingNumber,
    required String status,
    required dynamic fare,
    bool canDriverCancel = false,
  }) {
    if (_isPerformingOrderAction) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: CircularProgressIndicator(color: RaftarColors.primary),
        ),
      );
    }

    if (status == 'REQUESTED') {
      return Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: RaftarColors.error,
                side: const BorderSide(color: RaftarColors.error),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Order skipped')),
                );
                _fetchDashboard();
              },
              child: const Text('Decline'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: RaftarColors.primary,
                foregroundColor: RaftarColors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                elevation: 2,
              ),
              onPressed: () => _executeTripStep(bookingId, 'accept', fare, bookingNumber),
              child: const Text('Accept Order', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
          ),
        ],
      );
    } else if (status == 'DRIVER_ASSIGNED' || status == 'DRIVER_ARRIVING') {
      return ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: RaftarColors.primary,
          foregroundColor: RaftarColors.white,
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 2,
        ),
        icon: const Icon(Icons.navigation_rounded),
        label: const Text('Go to Pickup (I Have Arrived)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        onPressed: () => _executeTripStep(bookingId, 'arrived', fare, bookingNumber),
      );
    } else if (status == 'DRIVER_ARRIVED') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: RaftarColors.primary,
              foregroundColor: RaftarColors.white,
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              elevation: 2,
            ),
            icon: const Icon(Icons.key_rounded),
            label: const Text('Enter Pickup OTP & Start Trip', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            onPressed: () async {
              final otp = await _promptStartTripOtp(context);
              if (otp != null && otp.isNotEmpty) {
                _executeTripStep(bookingId, 'start', fare, bookingNumber, otp: otp);
              }
            },
          ),
          if (canDriverCancel) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: RaftarColors.error,
                side: const BorderSide(color: RaftarColors.error),
                minimumSize: const Size.fromHeight(44),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              icon: const Icon(Icons.cancel_outlined, size: 18),
              label: const Text('Cancel Trip (Customer No-Show)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              onPressed: () async {
                final reason = await _promptCancelReason(context);
                if (reason != null && reason.isNotEmpty) {
                  _executeTripStep(
                    bookingId,
                    'cancel',
                    fare,
                    bookingNumber,
                    cancelReason: reason,
                  );
                }
              },
            ),
          ],
        ],
      );
    } else if (status == 'TRIP_STARTED') {
      return ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: RaftarColors.primary,
          foregroundColor: RaftarColors.white,
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 2,
        ),
        icon: const Icon(Icons.check_circle_rounded),
        label: const Text('Complete Delivery', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        onPressed: () => _executeTripStep(bookingId, 'complete', fare, bookingNumber),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildQuickActionsGrid() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Quick Actions',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: RaftarColors.textPrimary,
          ),
        ),
        const SizedBox(height: RaftarSpacing.sm),
        Row(
          children: [
            Expanded(
              child: _buildActionTile(
                title: 'My Trips',
                subtitle: 'History & Orders',
                icon: Icons.history_rounded,
                color: RaftarColors.primary,
                onTap: () => context.go(Routes.trips),
              ),
            ),
            const SizedBox(width: RaftarSpacing.sm),
            Expanded(
              child: _buildActionTile(
                title: 'Earnings',
                subtitle: 'Wallet & Payouts',
                icon: Icons.account_balance_wallet_outlined,
                color: RaftarColors.primary,
                onTap: () => context.go(Routes.wallet),
              ),
            ),
          ],
        ),
        const SizedBox(height: RaftarSpacing.sm),
        Row(
          children: [
            Expanded(
              child: _buildActionTile(
                title: 'Support',
                subtitle: '24/7 Helpline',
                icon: Icons.support_agent_outlined,
                color: RaftarColors.warning,
                onTap: () => context.push(Routes.helpline),
              ),
            ),
            const SizedBox(width: RaftarSpacing.sm),
            Expanded(
              child: _buildActionTile(
                title: 'Documents',
                subtitle: 'RC & DL Status',
                icon: Icons.badge_outlined,
                color: RaftarColors.primary,
                onTap: () => context.push(Routes.documents),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildActionTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(RaftarSpacing.md),
        decoration: BoxDecoration(
          color: RaftarColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: RaftarColors.border),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: color.withValues(alpha: 0.15),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(width: RaftarSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: RaftarColors.textPrimary),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 10, color: RaftarColors.textPrimary.withValues(alpha: 0.6)),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IncomingOrderModal extends StatefulWidget {
  const _IncomingOrderModal({required this.order});
  final Map<String, dynamic> order;

  @override
  State<_IncomingOrderModal> createState() => _IncomingOrderModalState();
}

class _IncomingOrderModalState extends State<_IncomingOrderModal>
    with SingleTickerProviderStateMixin {
  late AnimationController _timerController;

  @override
  void initState() {
    super.initState();
    _timerController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 105),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          if (mounted) Navigator.of(context).pop(false);
        }
      });
    _timerController.forward();
  }

  @override
  void dispose() {
    _timerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final num rawFare = widget.order['estimatedFare'] ?? widget.order['finalFare'] ?? 0;
    final int fare = rawFare.toInt();
    final pickupRaw = widget.order['pickup'];
    final dropRaw = widget.order['drop'];
    final pickupStr = (pickupRaw is Map ? pickupRaw['address'] : widget.order['pickupAddress'])?.toString();
    final pickup = (pickupStr != null && pickupStr.isNotEmpty && pickupStr != 'Pickup Address')
        ? pickupStr
        : 'Address unavailable';
    final dropStr = (dropRaw is Map ? dropRaw['address'] : widget.order['dropAddress'])?.toString();
    final drop = (dropStr != null && dropStr.isNotEmpty && dropStr != 'Drop Address')
        ? dropStr
        : 'Address unavailable';
    final dist = widget.order['estimatedDistanceKm'] ?? '—';
    final dur = widget.order['estimatedDurationMin'] ?? '—';
    final pkg = widget.order['packageType'] ?? 'Goods';
    final distToPickup = widget.order['distanceToPickupKm'] != null ? '${widget.order['distanceToPickupKm']} km away' : null;

    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.background,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: RaftarColors.border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Countdown Timer Header matching Image 1 (00:01:45)
          AnimatedBuilder(
            animation: _timerController,
            builder: (context, child) {
              final remainingSec = ((1.0 - _timerController.value) * 105).ceil();
              final minutes = (remainingSec ~/ 60).toString().padLeft(2, '0');
              final seconds = (remainingSec % 60).toString().padLeft(2, '0');
              final timerText = '00:$minutes:$seconds';

              return Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: RaftarColors.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: RaftarColors.primary.withValues(alpha: 0.3)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.bolt_rounded, size: 14, color: RaftarColors.primary),
                            SizedBox(width: 4),
                            Text(
                              'NEW BOOKING REQUEST',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: RaftarColors.primary,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: RaftarColors.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: remainingSec < 15 ? RaftarColors.error : RaftarColors.primary.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.timer_outlined,
                              size: 14,
                              color: remainingSec < 15 ? RaftarColors.error : RaftarColors.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              timerText,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: remainingSec < 15 ? RaftarColors.error : RaftarColors.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: 1.0 - _timerController.value,
                      minHeight: 5,
                      backgroundColor: RaftarColors.surface,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        remainingSec < 15 ? RaftarColors.error : RaftarColors.primary,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: RaftarColors.primary.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.local_shipping_rounded, color: RaftarColors.primary, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Estimated Earnings',
                        style: TextStyle(fontSize: 12, color: RaftarColors.textPrimary, fontWeight: FontWeight.w500),
                      ),
                      Text(
                        '📍 $distToPickup',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: RaftarColors.primary),
                      ),
                    ],
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(
                  color: RaftarColors.primary.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: RaftarColors.primary.withValues(alpha: 0.4)),
                ),
                child: Text(
                  // After 15% commission, which is not taken on the toll.
                  '₹${(((fare as num) - ((widget.order['tollAmount'] as num?) ?? 0)) * 0.85 + ((widget.order['tollAmount'] as num?) ?? 0)).round()}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 24,
                    color: RaftarColors.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: RaftarColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: RaftarColors.border),
            ),
            child: Row(
              children: [
                const Icon(Icons.inventory_2_outlined, size: 16, color: RaftarColors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$pkg • $dist km ($dur mins)',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaftarColors.textPrimary),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: RaftarColors.primary.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.circle, color: RaftarColors.primary, size: 8),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  pickup,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaftarColors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: RaftarColors.error.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.location_on, color: RaftarColors.error, size: 10),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  drop,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaftarColors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: BorderSide(color: RaftarColors.border),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text('Decline', style: TextStyle(color: RaftarColors.textPrimary)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: RaftarColors.primary,
                    foregroundColor: RaftarColors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    elevation: 3,
                  ),
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Accept Order', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  ),
);
  }
}

