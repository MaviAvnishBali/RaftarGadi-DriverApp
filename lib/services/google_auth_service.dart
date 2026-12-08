import 'package:core/core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:repositories/repositories.dart';
import 'package:shared_models/shared_models.dart';

class DriverGoogleAuthService {
  DriverGoogleAuthService._();

  static final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: ['email', 'profile'],
  );

  static Future<Result<AppUser>> signIn({
    required AuthRepository authRepository,
  }) async {
    try {
      final account = await _googleSignIn.signIn();
      if (account == null) {
        return failure(const UnknownFailure('Google Sign-In was cancelled'));
      }

      final auth = await account.authentication;
      String? tokenToVerify = auth.idToken;

      if (Firebase.apps.isNotEmpty && auth.idToken != null) {
        try {
          final cred = GoogleAuthProvider.credential(
            accessToken: auth.accessToken,
            idToken: auth.idToken,
          );
          final userCred = await FirebaseAuth.instance.signInWithCredential(cred);
          final fbToken = await userCred.user?.getIdToken();
          if (fbToken != null && fbToken.isNotEmpty) {
            tokenToVerify = fbToken;
          }
        } catch (_) {}
      }

      if (tokenToVerify == null || tokenToVerify.isEmpty) {
        return failure(const UnknownFailure('Google ID token not available'));
      }

      return authRepository.googleLogin(idToken: tokenToVerify, role: 'DRIVER');
    } catch (e) {
      return failure(UnknownFailure('Google Sign-In failed: $e'));
    }
  }
}
