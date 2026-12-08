import 'package:design_system/design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:repositories/repositories.dart';

/// What every driver uploads: server type, title, help text, icon.
const _documents = [
  ('LICENSE', 'Driving licence', 'Front side, all details readable', Icons.drive_eta_rounded),
  ('AADHAAR', 'Aadhaar (masked)', 'Use the masked Aadhaar: only the last 4 digits visible', Icons.badge_rounded),
  ('RC', 'Vehicle registration (RC)', 'Registration certificate of your vehicle', Icons.local_shipping_rounded),
  ('INSURANCE', 'Vehicle insurance', 'The policy that is valid today', Icons.security_rounded),
  ('PHOTO', 'Your photo', 'A clear selfie, face fully visible', Icons.face_rounded),
];

class DriverDocumentsScreen extends ConsumerStatefulWidget {
  const DriverDocumentsScreen({super.key});

  @override
  ConsumerState<DriverDocumentsScreen> createState() => _DriverDocumentsScreenState();
}

class _DriverDocumentsScreenState extends ConsumerState<DriverDocumentsScreen> {
  Map<String, dynamic>? _profile;
  String? _error;
  String? _uploading;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final result = await ref.read(driverRepositoryProvider).getProfile();
    if (!mounted) return;
    result.match(
      (failure) => setState(() => _error = failure.message),
      (data) => setState(() {
        _profile = data;
        _error = null;
      }),
    );
  }

  void _say(String message) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _upload(String type) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_rounded),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    XFile? photo;
    try {
      // Resized so it stays readable and well under the server's 5 MB limit.
      photo = await ImagePicker().pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 80,
        preferredCameraDevice: type == 'PHOTO' ? CameraDevice.front : CameraDevice.rear,
      );
    } catch (_) {
      if (mounted) _say('Could not open the camera or gallery.');
      return;
    }
    if (photo == null || !mounted) return;

    setState(() => _uploading = type);
    final result = await ref.read(driverRepositoryProvider).uploadDocument(type, photo.path);
    if (!mounted) return;
    setState(() => _uploading = null);
    result.match(
      (failure) => _say('Upload failed: ${failure.message}'),
      (_) {
        _say('Uploaded. We will review it.');
        _load();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = _profile;
    return Scaffold(
      backgroundColor: RaftarColors.surfaceMuted,
      appBar: AppBar(
        title: const Text('Documents', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: RaftarColors.navy,
        titleTextStyle: RaftarTheme.navyTitleStyle,
        systemOverlayStyle: RaftarTheme.navyOverlayStyle,
        foregroundColor: RaftarColors.white,
      ),
      body: profile == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : TextButton(onPressed: _load, child: Text('$_error\nTap to retry')),
            )
          : RefreshIndicator(onRefresh: _load, child: _list(profile)),
    );
  }

  Widget _list(Map<String, dynamic> profile) {
    final uploaded = {
      for (final d in (profile['documents'] as List? ?? const []))
        (d as Map)['documentType']: d,
    };
    final kyc = '${profile['kycStatus'] ?? 'PENDING'}';
    final missing = _documents.where((d) => !uploaded.containsKey(d.$1)).length;
    final message = switch (kyc) {
      'APPROVED' => 'You are approved. Replacing an approved document sends you back for review.',
      'REJECTED' => 'A document was rejected. Upload it again.',
      _ when missing > 0 => 'Upload $missing more to be reviewed.',
      _ => 'Your documents are under review.',
    };
    return ListView(
      padding: const EdgeInsets.all(RaftarSpacing.md),
      children: [
        RaftarCard(child: Text(message, style: const TextStyle(fontWeight: FontWeight.bold))),
        for (final (type, title, help, icon) in _documents) ...[
          const SizedBox(height: RaftarSpacing.sm),
          _card(type, title, help, icon, uploaded[type]),
        ],
      ],
    );
  }

  Widget _card(String type, String title, String help, IconData icon, Map<dynamic, dynamic>? doc) {
    final (label, color) = switch (doc?['status']) {
      'APPROVED' => ('Approved', RaftarColors.success),
      'REJECTED' => ('Rejected', RaftarColors.error),
      'PENDING' => ('Under review', RaftarColors.warning),
      _ => ('Not uploaded', RaftarColors.textSecondary),
    };
    final reason = doc?['rejectionReason'] as String?;
    return RaftarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: RaftarColors.primary),
              const SizedBox(width: RaftarSpacing.sm),
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
              Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
            ],
          ),
          const SizedBox(height: RaftarSpacing.xs),
          Text(help, style: TextStyle(fontSize: 12, color: RaftarColors.textSecondary)),
          if (reason != null)
            Text('Reason: $reason', style: const TextStyle(color: RaftarColors.error, fontSize: 12)),
          Align(
            alignment: Alignment.centerRight,
            child: _uploading == type
                ? const Padding(
                    padding: EdgeInsets.all(RaftarSpacing.sm),
                    child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : TextButton.icon(
                    icon: const Icon(Icons.upload_rounded, size: 18),
                    label: Text(doc == null ? 'Upload' : 'Replace'),
                    onPressed: _uploading == null ? () => _upload(type) : null,
                  ),
          ),
        ],
      ),
    );
  }
}
