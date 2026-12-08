import 'package:core/core.dart';
import 'package:driver_app/features/home/home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MockApiClient implements ApiClient {
  @override
  String? get authToken => 'tok';
  @override
  String? get refreshToken => null;
  @override
  void setAuthToken(String? token) {}
  @override
  void setRefreshToken(String? token) {}
  @override
  void setOnUnauthorized(void Function()? callback) {}
  @override
  void setOnTokensRefreshed(void Function(String, String?)? callback) {}

  @override
  Future<dynamic> get(String path, {Query? query}) async {
    if (path.contains('driver-settings')) {
      return {'showBookingAmountToDriver': true};
    }
    if (path.contains('dashboard')) {
      return {
        'driver': {
          'status': 'OFFLINE',
          'kycStatus': 'APPROVED',
          'homeAddress': 'Sector 6',
          'goHomeModeEnabled': false,
        },
        'today': {'earnings': 100, 'tripsCount': 1},
        'wallet': {'balance': 500},
        'activeBooking': {
          'id': 'b1',
          'bookingNumber': 'RG-999',
          'status': 'DRIVER_ARRIVED',
          'estimatedFare': 450,
          'driverArrivedAt': DateTime.now().toIso8601String(),
        },
      };
    }
    return {};
  }

  @override
  Future<dynamic> post(String path, {Object? body}) async => {};
  @override
  Future<dynamic> put(String path, {Object? body}) async => {};
  @override
  Future<dynamic> patch(String path, {Object? body}) async => {};
  @override
  Future<dynamic> delete(String path, {Object? body}) async => {};
}

void main() {
  testWidgets('HomeScreen renders without framework assertion', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(_MockApiClient())],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(HomeScreen), findsOneWidget);
  });
}
