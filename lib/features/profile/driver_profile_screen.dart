import 'package:core/core.dart';
import 'package:design_system/design_system.dart';
import 'package:driver_app/app/router/routes.dart';
import 'package:driver_app/session/session_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:repositories/repositories.dart';

class DriverProfileScreen extends ConsumerStatefulWidget {
  const DriverProfileScreen({super.key});

  @override
  ConsumerState<DriverProfileScreen> createState() => _DriverProfileScreenState();
}

class _DriverProfileScreenState extends ConsumerState<DriverProfileScreen> {
  bool _isLoading = true;
  String? _errorMessage;
  Map<String, dynamic>? _profileData;

  @override
  void initState() {
    super.initState();
    _fetchProfile();
  }

  Future<void> _fetchProfile() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final repo = ref.read(driverRepositoryProvider);
    final result = await repo.getProfile();

    if (!mounted) return;

    result.match(
      (failure) {
        setState(() {
          _isLoading = false;
          _errorMessage = failure.message;
        });
      },
      (data) {
        setState(() {
          _isLoading = false;
          _profileData = data;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionControllerProvider);
    final user = session.user;

    final driver = _profileData ?? {};
    final vehicle = driver['vehicle'] as Map<String, dynamic>?;
    final vehicleType = vehicle?['vehicleType'] as Map<String, dynamic>?;

    final fullName = driver['aadhaarName'] ?? user?.fullName ?? 'Driver Partner';
    final phone = user?.phone ?? driver['user']?['phone'] ?? '';
    final rating = (driver['avgRating'] ?? 0).toDouble();
    final kycStatus = (driver['kycStatus'] ?? 'PENDING').toString();
    final isKycApproved = kycStatus == 'APPROVED' || kycStatus == 'VERIFIED';

    final regNumber = vehicle?['registrationNumber'] ?? 'Not registered';
    final model = vehicle?['model'] ?? '—';
    final vehicleTypeName = vehicleType?['name'] ?? '—';

    return Scaffold(
      backgroundColor: RaftarColors.surfaceMuted,
      appBar: AppBar(
        title: const Text('Driver Profile', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: RaftarColors.navy,
        titleTextStyle: RaftarTheme.navyTitleStyle,
        systemOverlayStyle: RaftarTheme.navyOverlayStyle,
        foregroundColor: RaftarColors.white,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Profile',
            onPressed: _fetchProfile,
          ),
        ],
      ),
      body: _isLoading && _profileData == null
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null && _profileData == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(RaftarSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline_rounded, color: RaftarColors.error, size: 48),
                        const SizedBox(height: RaftarSpacing.md),
                        Text(_errorMessage!, textAlign: TextAlign.center),
                        const SizedBox(height: RaftarSpacing.md),
                        ElevatedButton(onPressed: _fetchProfile, child: const Text('Retry')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _fetchProfile,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(RaftarSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header Card
              _buildHeaderCard(fullName, phone, rating, isKycApproved),
              const SizedBox(height: RaftarSpacing.md),

              // Vehicle Information Card
              _buildVehicleCard(model, regNumber, vehicleTypeName),
              const SizedBox(height: RaftarSpacing.md),

              // Home Location Card (Go Home Mode)
              _buildHomeLocationCard(driver),
              const SizedBox(height: RaftarSpacing.md),

              // KYC & Verification Documents Checklist
              _buildKycChecklist(driver, isKycApproved),
              const SizedBox(height: RaftarSpacing.md),

              // Support & Safety Section
              _buildSupportSection(),
              const SizedBox(height: RaftarSpacing.md),

              // App Settings & Preferences
              _buildSettingsSection(),
              const SizedBox(height: RaftarSpacing.md),

              // Logout Button
              _buildLogoutButton(),
              const SizedBox(height: RaftarSpacing.xxl),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(String name, String phone, double rating, bool isVerified) {
    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      padding: const EdgeInsets.all(RaftarSpacing.md),
      child: Row(
        children: [
          Stack(
            children: [
              CircleAvatar(
                radius: 32,
                backgroundColor: RaftarColors.primary.withValues(alpha: 0.15),
                child: const Icon(Icons.person, size: 40, color: RaftarColors.primary),
              ),
              if (isVerified)
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: CircleAvatar(
                    radius: 10,
                    backgroundColor: RaftarColors.surface,
                    child: Icon(Icons.check_circle, size: 18, color: RaftarColors.success),
                  ),
                ),
            ],
          ),
          const SizedBox(width: RaftarSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: RaftarColors.textPrimary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: isVerified ? RaftarColors.primaryContainer : RaftarColors.warning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        isVerified ? 'Verified' : 'Under Review',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: isVerified ? RaftarColors.success : RaftarColors.warning,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(phone, style: TextStyle(fontSize: 13, color: RaftarColors.textSecondary)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.star, size: 16, color: RaftarColors.warning),
                    const SizedBox(width: 4),
                    Text(
                      rating.toStringAsFixed(1),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 8),
                    Text('•  Partner Driver', style: TextStyle(fontSize: 12, color: RaftarColors.textTertiary)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVehicleCard(String model, String regNumber, String typeName) {
    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      padding: const EdgeInsets.all(RaftarSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Assigned Vehicle',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: RaftarColors.textPrimary,
                    ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: RaftarColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: RaftarColors.warning),
                ),
                child: Text(
                  'COMMERCIAL',
                  style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: RaftarColors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.sm),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: RaftarColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.local_shipping_outlined, color: RaftarColors.warning, size: 28),
              ),
              const SizedBox(width: RaftarSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: RaftarColors.textPrimary),
                    ),
                    Text(
                      typeName,
                      style: TextStyle(fontSize: 12, color: RaftarColors.textSecondary),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: RaftarColors.warning,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: RaftarColors.textPrimary, width: 1.5),
                ),
                child: Text(
                  regNumber,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    color: RaftarColors.textPrimary,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHomeLocationCard(Map<String, dynamic> driver) {
    final homeAddress = (driver['homeAddress'] ?? '').toString();
    final hasHome = homeAddress.isNotEmpty && driver['homeLat'] != null;

    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      padding: const EdgeInsets.all(RaftarSpacing.md),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: RaftarColors.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.home_rounded, color: RaftarColors.primary, size: 26),
          ),
          const SizedBox(width: RaftarSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Home Location (Go Home Mode)',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: RaftarColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hasHome ? homeAddress : 'Not set — add to receive trips towards home',
                  style: TextStyle(fontSize: 12, color: RaftarColors.textSecondary),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _showEditHomeLocationDialog(driver),
            child: Text(hasHome ? 'Edit' : 'Set'),
          ),
        ],
      ),
    );
  }

  Future<void> _showEditHomeLocationDialog(Map<String, dynamic> driver) async {
    final addressCtrl = TextEditingController(
      text: (driver['homeAddress'] ?? '').toString(),
    );
    double? lat = (driver['homeLat'] as num?)?.toDouble();
    double? lng = (driver['homeLng'] as num?)?.toDouble();
    bool locating = false;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Set Home Location'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: addressCtrl,
                decoration: const InputDecoration(
                  labelText: 'Home Address / Landmark',
                  hintText: 'e.g. Sector 6, Rourkela',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: RaftarSpacing.md),
              OutlinedButton.icon(
                onPressed: locating
                    ? null
                    : () async {
                        setDialogState(() => locating = true);
                        try {
                          final pos = await Geolocator.getCurrentPosition();
                          setDialogState(() {
                            lat = pos.latitude;
                            lng = pos.longitude;
                            locating = false;
                            if (addressCtrl.text.trim().isEmpty) {
                              addressCtrl.text =
                                  'Home (${lat!.toStringAsFixed(4)}, ${lng!.toStringAsFixed(4)})';
                            }
                          });
                        } catch (e) {
                          setDialogState(() => locating = false);
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Could not fetch GPS: $e')),
                          );
                        }
                      },
                icon: locating
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.my_location_rounded, size: 18),
                label: Text(
                  lat != null
                      ? 'GPS Captured (${lat!.toStringAsFixed(4)}, ${lng!.toStringAsFixed(4)})'
                      : 'Use Current GPS Location',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (addressCtrl.text.trim().isEmpty || lat == null || lng == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Enter address and capture GPS coordinates first.'),
                          ),
                        );
                        return;
                      }
                      setDialogState(() => saving = true);
                      try {
                        await ref.read(apiClientProvider).put(
                          '/api/v1/drivers/me/home-location',
                          body: {
                            'homeAddress': addressCtrl.text.trim(),
                            'homeLat': lat,
                            'homeLng': lng,
                          },
                        );
                        if (!mounted) return;
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Home location saved!'),
                            backgroundColor: RaftarColors.success,
                          ),
                        );
                        _fetchProfile();
                      } catch (e) {
                        setDialogState(() => saving = false);
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Failed: $e')),
                        );
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKycChecklist(Map<String, dynamic> driver, bool isVerified) {
    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      padding: const EdgeInsets.all(RaftarSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Regulatory Compliance & KYC',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: RaftarColors.textPrimary,
                    ),
              ),
              TextButton(
                onPressed: () => context.push(Routes.documents),
                child: const Text('View All', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: RaftarSpacing.xs),
          _buildDocumentCheckItem(
            title: 'Commercial Driving License (DL)',
            subtitle: 'Valid for Light & Medium Goods Vehicle',
            isVerified: isVerified,
          ),
          const Divider(height: 16),
          _buildDocumentCheckItem(
            title: 'Aadhaar Identity Verification',
            subtitle: 'Government Identity Verified',
            isVerified: isVerified,
          ),
          const Divider(height: 16),
          _buildDocumentCheckItem(
            title: 'Vehicle Registration Certificate (RC)',
            subtitle: 'Yellow Commercial Plate Verified',
            isVerified: isVerified,
          ),
          const Divider(height: 16),
          _buildDocumentCheckItem(
            title: 'Commercial Vehicle Insurance',
            subtitle: 'Comprehensive Goods Carrier Policy',
            isVerified: isVerified,
          ),
        ],
      ),
    );
  }

  Widget _buildDocumentCheckItem({
    required String title,
    required String subtitle,
    required bool isVerified,
  }) {
    return Row(
      children: [
        Icon(
          isVerified ? Icons.check_circle : Icons.hourglass_top,
          color: isVerified ? RaftarColors.success : RaftarColors.warning,
          size: 20,
        ),
        const SizedBox(width: RaftarSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: RaftarColors.textPrimary)),
              Text(subtitle, style: TextStyle(fontSize: 11, color: RaftarColors.textSecondary)),
            ],
          ),
        ),
        Text(
          isVerified ? 'Active' : 'Pending',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: isVerified ? RaftarColors.success : RaftarColors.warning,
          ),
        ),
      ],
    );
  }

  Widget _buildSupportSection() {
    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.support_agent, color: RaftarColors.primary),
            title: const Text('24x7 Partner Helpline & FAQs', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: const Text('Emergency support & common questions', style: TextStyle(fontSize: 12)),
            trailing: Icon(Icons.chevron_right, size: 20, color: RaftarColors.textTertiary),
            onTap: () => context.push(Routes.helpline),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.chat_bubble_outline, color: RaftarColors.primary),
            title: const Text('Live Support Chat', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: const Text('Chat live with support executive', style: TextStyle(fontSize: 12)),
            trailing: Icon(Icons.chevron_right, size: 20, color: RaftarColors.textTertiary),
            onTap: () => context.push(Routes.supportChat),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsSection() {
    return Container(
      decoration: BoxDecoration(
        color: RaftarColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: RaftarColors.border),
      ),
      child: Column(
        children: [
          ListTile(
            leading: Icon(Icons.language, color: RaftarColors.textPrimary),
            title: const Text('App Language', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: const Text('English (Default)', style: TextStyle(fontSize: 12)),
            trailing: Icon(Icons.chevron_right, size: 20, color: RaftarColors.textTertiary),
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Language selection: English & Hindi supported')),
              );
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: Icon(Icons.info_outline, color: RaftarColors.textSecondary),
            title: Text('App Version', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: Text('Raftar Gaddi Partner v1.0.0 (Production Build)', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildLogoutButton() {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: RaftarColors.error,
        side: const BorderSide(color: RaftarColors.error),
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      icon: const Icon(Icons.logout),
      label: const Text('Logout from Partner Account', style: TextStyle(fontWeight: FontWeight.bold)),
      onPressed: () {
        showDialog(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            title: const Text('Sign Out'),
            content: const Text('Are you sure you want to sign out from your driver partner account?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: RaftarColors.error,
                  foregroundColor: Colors.white,
                ),
                onPressed: () {
                  Navigator.pop(dialogCtx);
                  ref.read(sessionControllerProvider.notifier).signOut();
                },
                child: const Text('Logout'),
              ),
            ],
          ),
        );
      },
    );
  }
}
