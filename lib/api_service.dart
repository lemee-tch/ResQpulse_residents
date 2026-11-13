import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'push_notification.dart'; // navigatorKey, unregisterFcmToken()
import 'phone_call.dart'; // openDialer()
import 'home.dart'; // for HomeScreen

class ApiService {
  // Live server: 'https://mydomain.com/api'
  static const String baseUrl = 'https://resqpulse.com/api';

  // ── Token helpers ─────────────────────────────────────────────────

  static Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token');
  }

  static Future<void> saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('auth_token', token);
  }

  static Future<void> saveUser(Map<String, dynamic> user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user', jsonEncode(user));
  }

  static Future<Map<String, dynamic>?> getUser() async {
    final prefs = await SharedPreferences.getInstance();
    final userStr = prefs.getString('user');
    if (userStr == null) return null;
    return jsonDecode(userStr);
  }

  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('user');
  }

  static Future<bool> isLoggedIn() async {
    final token = await getToken();
    return token != null && token.isNotEmpty;
  }

  // ── Guest details ─────────────────────────────────────────────────
  // Guests must give their first name, last name and mobile number before
  // an SOS (the server rejects a guest SOS without them). Kept on this
  // phone so a guest only types them once — logging in or out doesn't
  // clear them.

  /// {'first_name', 'last_name', 'mobile'} as last saved ('' for any that
  /// is missing), or null if nothing was saved yet.
  static Future<Map<String, String>?> getGuestDetails() async {
    final prefs = await SharedPreferences.getInstance();
    final first = prefs.getString('guest_first_name') ?? '';
    final last = prefs.getString('guest_last_name') ?? '';
    final mobile = prefs.getString('guest_mobile') ?? '';
    if (first.isEmpty && last.isEmpty && mobile.isEmpty) return null;
    return {'first_name': first, 'last_name': last, 'mobile': mobile};
  }

  static Future<void> saveGuestDetails({
    required String firstName,
    required String lastName,
    required String mobile,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('guest_first_name', firstName);
    await prefs.setString('guest_last_name', lastName);
    await prefs.setString('guest_mobile', mobile);
    await prefs.remove('guest_name'); // saved by an earlier version
  }

  /// The login [_forceGuestMode] last ended. Two calls can come back 401
  /// for the same login (Home asks for the profile and the alerts at the
  /// same time): only the first one opens Home, so the second doesn't
  /// close the "Account blocked" pop-up the first one showed.
  static String? _endedToken;

  /// Called whenever the server says a session is no longer valid
  /// (401 on an authenticated endpoint) — most commonly because an
  /// admin rejected/removed the account, revoking its tokens. Clears
  /// the local session and bounces the person straight to guest mode,
  /// no matter which screen they're currently on.
  ///
  /// [notice] is MDRRMO's reason when it blocked the account (item 54,
  /// [_blockedNotice]): shown in a pop-up over Home.
  static Future<void> _forceGuestMode({String? notice}) async {
    final token = await getToken();
    // No login left: an earlier 401 already opened Home in guest mode.
    final alreadyEnded = token == null || token == _endedToken;

    if (!alreadyEnded) {
      _endedToken = token;
      await clearSession();
      // This phone stops getting the removed account's notifications.
      unawaited(unregisterFcmToken());
      final ctx = navigatorKey.currentContext;
      if (ctx != null) {
        Navigator.of(ctx).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const HomeScreen(isGuest: true)),
          (route) => false,
        );
      }
    }

    if (notice != null) _showBlockedNotice('Account blocked', notice);
  }

  // ── Blocked by MDRRMO (item 54) ───────────────────────────────────
  // MDRRMO can block a fake or prank account (admin: Residents
  // Verification → Block). The server then refuses it with
  // "blocked": true and the reason:
  //  - 401 on any signed-in call, a report or an SOS — that login is
  //    ended, and the app goes back to guest mode ([_forceGuestMode]);
  //  - 403 on Log In, and on a guest report or SOS with that account's
  //    mobile number.
  // Either way the app shows the reason in a pop-up, with Call MDRRMO.

  /// MDRRMO Rosales' hotline (as on the SOS screen and About).
  static const String _mdrrmoHotline = '#2441';

  static bool _blockedNoticeShowing = false;

  /// MDRRMO's reason, when the reply says the account or number was
  /// blocked ("blocked": true). Null for any other reply.
  static String? _blockedNotice(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map && data['blocked'] == true) {
        final message = data['message']?.toString().trim() ?? '';
        return message.isNotEmpty
            ? message
            : 'This was blocked by MDRRMO. If you think this is a mistake, '
                  'call MDRRMO Rosales.';
      }
    } catch (_) {
      // Not JSON (e.g. a maintenance page): not a block.
    }
    return null;
  }

  /// The pop-up for [_blockedNotice]: MDRRMO's reason, the hotline, and
  /// Call MDRRMO — the hotline still works for a blocked resident. Shown
  /// over whatever screen is open; only one at a time.
  static void _showBlockedNotice(String title, String message) {
    final ctx = navigatorKey.currentContext;
    if (ctx == null || _blockedNoticeShowing) return;
    _blockedNoticeShowing = true;

    const Color red = Color(0xFFD32F2F);

    showDialog<void>(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.block, color: red),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: const TextStyle(height: 1.4)),
            const SizedBox(height: 12),
            const Text(
              'MDRRMO Rosales hotline: $_mdrrmoHotline',
              style: TextStyle(color: Colors.black54, fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('OK'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: red,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => openDialer(_mdrrmoHotline),
            icon: const Icon(Icons.call, size: 18),
            label: const Text('Call MDRRMO'),
          ),
        ],
      ),
    ).whenComplete(() => _blockedNoticeShowing = false);
  }

  /// A guest report or SOS with the mobile number of an account MDRRMO
  /// blocked (403): the reason in a pop-up, and a short line for the
  /// screen's own error.
  static ApiResponse _blockedNumber(http.Response response) {
    _showBlockedNotice('Number blocked', _blockedNotice(response)!);
    return ApiResponse.error(
      'This mobile number was blocked by MDRRMO.',
      statusCode: 403,
    );
  }

  /// What a screen says when MDRRMO blocked the account — the reason is
  /// in the pop-up.
  static const String _blockedAccountLine =
      'This account was blocked by MDRRMO.';

  /// A 401 from a signed-in call: ends the login ([_forceGuestMode]).
  /// Returns [_blockedAccountLine] when MDRRMO blocked the account (the
  /// pop-up says why), or null for any other 401.
  static Future<String?> _endLogin(http.Response response) async {
    final blocked = _blockedNotice(response);
    await _forceGuestMode(notice: blocked);
    return blocked == null ? null : _blockedAccountLine;
  }

  // ── Headers ───────────────────────────────────────────────────────

  static Future<Map<String, String>> _authHeaders() async {
    final token = await getToken();
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  static const Map<String, String> _baseHeaders = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  // ── AUTH ──────────────────────────────────────────────────────────

  /// Logs in with the email OR the mobile number ([login]) — residents who
  /// signed up with a mobile number have no email.
  static Future<ApiResponse> login({
    required String login,
    required String password,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/login'),
            headers: _baseHeaders,
            body: jsonEncode({
              'login': login,
              // Older servers only read "email".
              if (login.contains('@')) 'email': login,
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        await saveToken(data['token']);
        await saveUser(data['citizen']);
        return ApiResponse.success(data);
      }

      // MDRRMO blocked the account (item 54): the reason, in a pop-up.
      if (response.statusCode == 403 && data['blocked'] == true) {
        _showBlockedNotice('Account blocked', _blockedNotice(response)!);
        return ApiResponse.error(_blockedAccountLine, statusCode: 403);
      }

      if (response.statusCode == 403 && data['needs_verification'] == true) {
        return ApiResponse.error(
          data['message'] ?? 'Please verify your account first.',
          data: {
            'email': data['email'],
            'mobile': data['mobile'],
            // 'sms' for an account that logs in with its mobile number.
            'verify_via': data['verify_via'] ?? 'email',
          },
        );
      }

      return ApiResponse.error(
        data['message'] ?? 'Invalid email, mobile number or password.',
      );
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  static Future<ApiResponse> register({
    required String firstName,
    String? middleName,
    required String lastName,
    String? suffix,
    required String mobile,
    required String municipality,
    required String barangay,
    required String street,
    required String zone,
    // Optional (item 69): null or empty when the resident has no email.
    // The mobile number is required — they log in with it.
    String? email,
    required String password,
    File? validId,
    // The code is texted (item 69); the server emails it instead when
    // texts can't be sent and there's an email, and says where it went.
    // 'sms' is still sent for servers from before item 69.
    String verifyVia = 'sms',
    // The email / mobile number and password the last "Send Code" used.
    // Sent when the resident changes their details after the code was
    // sent, so the server replaces that unfinished sign-up instead of
    // saying the email or mobile number is already taken.
    String? previousEmail,
    String? previousMobile,
    String? previousPassword,
    // The version of the Terms and Privacy Policy the resident agreed to
    // (item 64). The server needs the agreement to create the account.
    String? consentVersion,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/register');
      final request = http.MultipartRequest('POST', uri);

      request.headers['Accept'] = 'application/json';
      request.fields['first_name'] = firstName;
      if (middleName != null && middleName.isNotEmpty) {
        request.fields['middle_name'] = middleName;
      }
      request.fields['last_name'] = lastName;
      if (suffix != null && suffix.isNotEmpty) {
        request.fields['suffix'] = suffix;
      }
      request.fields['mobile'] = mobile;
      request.fields['municipality'] = municipality;
      request.fields['barangay'] = barangay;
      request.fields['street'] = street;
      request.fields['zone'] = zone;
      if (email != null && email.isNotEmpty) {
        request.fields['email'] = email;
      }
      request.fields['password'] = password;
      request.fields['verify_via'] = verifyVia;
      if (consentVersion != null) {
        request.fields['consent'] = '1';
        request.fields['consent_version'] = consentVersion;
      }
      if (previousEmail != null && previousEmail.isNotEmpty) {
        request.fields['previous_email'] = previousEmail;
      }
      if (previousMobile != null && previousMobile.isNotEmpty) {
        request.fields['previous_mobile'] = previousMobile;
      }
      if (previousPassword != null && previousPassword.isNotEmpty) {
        request.fields['previous_password'] = previousPassword;
      }

      if (validId != null) {
        request.files.add(
          await http.MultipartFile.fromPath('valid_id', validId.path),
        );
      }

      // Longer than a normal call: the ID photo is uploaded on mobile data.
      final streamedResponse = await request.send().timeout(
        const Duration(seconds: 60),
      );
      final response = await http.Response.fromStream(streamedResponse);
      final data = jsonDecode(response.body);

      if (response.statusCode == 201) {
        // No token yet — the resident must enter the code first.
        return ApiResponse.success(data);
      } else {
        if (data['errors'] != null) {
          final errors = data['errors'] as Map<String, dynamic>;
          final firstError = errors.values.first;
          final msg = firstError is List ? firstError.first : firstError;
          return ApiResponse.error(
            msg.toString(),
            statusCode: response.statusCode,
          );
        }
        // 503 with needs_email (item 69): texts can't be sent right now and
        // there's no email to send the code to.
        return ApiResponse.error(
          data['message'] ?? 'Registration failed.',
          data: data,
          statusCode: response.statusCode,
        );
      }
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Sends a 6-digit password-reset code (POST /forgot-password).
  ///
  /// [via] 'email' (default) emails it to [email]. 'sms' texts it to
  /// [mobile] — for accounts that log in with their mobile number
  /// (Api\AuthController::forgotPassword); the server answers the same
  /// whether or not the number has such an account. The code is then
  /// entered with [resetPassword], with the same email or number.
  static Future<ApiResponse> forgotPassword({
    String? email,
    String? mobile,
    String via = 'email',
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/forgot-password'),
            headers: _baseHeaders,
            body: jsonEncode({
              if (via != 'sms') 'email': email ?? '',
              if (via == 'sms') 'via': 'sms',
              if (via == 'sms') 'mobile': mobile ?? '',
            }),
          )
          // Longer than a normal call: the server may be sending a text.
          .timeout(const Duration(seconds: 20));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        return ApiResponse.success(data);
      }
      if (data is Map &&
          data['errors'] is Map &&
          (data['errors'] as Map).isNotEmpty) {
        final first = (data['errors'] as Map).values.first;
        final msg = first is List && first.isNotEmpty ? first.first : first;
        return ApiResponse.error(msg.toString());
      }
      return ApiResponse.error(data['message'] ?? 'Something went wrong.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Checks the sign-up code. The account is named by its [email], or by
  /// its [mobile] number for an account that has no email.
  static Future<ApiResponse> verifyEmail({
    String? email,
    String? mobile,
    required String otp,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/verify-email'),
            headers: _baseHeaders,
            body: jsonEncode({
              if (email != null && email.isNotEmpty) 'email': email,
              if ((email == null || email.isEmpty) && mobile != null)
                'mobile': mobile,
              'otp': otp,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        await saveToken(data['token']);
        await saveUser(data['citizen']);
        return ApiResponse.success(data);
      }
      return ApiResponse.error(data['message'] ?? 'Invalid or expired code.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Sends a new sign-up code — to the [email], or by text to the [mobile]
  /// number for an account that has no email.
  static Future<ApiResponse> resendVerificationOtp({
    String? email,
    String? mobile,
    // 'email' or 'sms' — where the new code goes ('email' for Create
    // Account's "Email me the code instead", item 69).
    String? verifyVia,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/resend-verification-otp'),
            headers: _baseHeaders,
            body: jsonEncode({
              if (email != null && email.isNotEmpty) 'email': email,
              if ((email == null || email.isEmpty) && mobile != null)
                'mobile': mobile,
              if (verifyVia != null) 'verify_via': verifyVia,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) return ApiResponse.success(data);
      return ApiResponse.error(data['message'] ?? 'Could not resend code.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Whether the server can send verification codes by SMS. Never fails —
  /// any error just means "email only".
  static Future<bool> isSmsVerificationAvailable() async =>
      (await smsAvailability()) == true;

  /// The same, but null when the server couldn't be asked (no internet,
  /// timeout, an error). Create Account (item 69) asks for the email only
  /// when the server says texts can't be sent; when it couldn't ask, it
  /// lets the server decide.
  static Future<bool?> smsAvailability() async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/verification-options'),
            headers: _baseHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      return data is Map ? data['sms'] == true : null;
    } catch (_) {
      return null;
    }
  }

  /// Sets the new password with the reset code. The account is named by
  /// its [email], or by its [mobile] number when the code was texted.
  static Future<ApiResponse> resetPassword({
    String? email,
    String? mobile,
    required String otp,
    required String password,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/reset-password'),
            headers: _baseHeaders,
            body: jsonEncode({
              if (email != null && email.isNotEmpty) 'email': email,
              if ((email == null || email.isEmpty) && mobile != null)
                'mobile': mobile,
              'otp': otp,
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        return ApiResponse.success(data);
      }
      // The first reason the server gave (item 62) — before, a refused
      // password or email only said "Validation failed".
      if (data is Map &&
          data['errors'] is Map &&
          (data['errors'] as Map).isNotEmpty) {
        final first = (data['errors'] as Map).values.first;
        final msg = first is List && first.isNotEmpty ? first.first : first;
        return ApiResponse.error(msg.toString());
      }
      return ApiResponse.error(data['message'] ?? 'Invalid or expired code.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Checks the saved login with the server and refreshes the saved
  /// profile.
  ///
  /// Only a rejected login (401 — e.g. an admin rejected or removed the
  /// account, which revokes its tokens) logs the resident out. A server
  /// error (500, maintenance) or no internet keeps them logged in, and the
  /// reply's statusCode says which it was (null = the server couldn't be
  /// reached). Before, any failed check cleared the login, so a moment of
  /// server trouble logged every resident out.
  static Future<ApiResponse> getMe() async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .get(Uri.parse('$baseUrl/me'), headers: headers)
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        await saveUser(data);
        return ApiResponse.success(data);
      }
      if (response.statusCode == 401) {
        // The token itself was rejected server-side — bounce to guest mode.
        // When MDRRMO blocked the account, a pop-up says why (item 54).
        final blocked = await _endLogin(response);
        return ApiResponse.error(
          blocked ?? 'Session expired. Please log in again.',
          statusCode: 401,
        );
      }
      return ApiResponse.error(
        'Could not check your account right now. Please try again later.',
        statusCode: response.statusCode,
      );
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Edit Profile screen — updates the name and address fields for the
  /// logged-in citizen. The email and mobile number are changed with a
  /// code instead (requestContactChange / confirmContactChange); pass the
  /// current [mobile] here — older servers still require it. Saves the
  /// fresh citizen record locally on success so every screen reading
  /// getUser() immediately reflects the change, no extra getMe()
  /// round-trip needed.
  static Future<ApiResponse> updateProfile({
    required String firstName,
    String? middleName,
    required String lastName,
    String? suffix,
    required String mobile,
    required String barangay,
    String? street,
    String? zone,
  }) async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .patch(
            Uri.parse('$baseUrl/profile'),
            headers: headers,
            body: jsonEncode({
              'first_name': firstName,
              'middle_name': middleName,
              'last_name': lastName,
              'suffix': suffix,
              'mobile': mobile,
              'barangay': barangay,
              'street': street,
              'zone': zone,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        await saveUser(data['citizen']);
        return ApiResponse.success(data);
      }
      if (response.statusCode == 401) {
        final blocked = await _endLogin(response);
        if (blocked != null) return ApiResponse.error(blocked, statusCode: 401);
      }
      if (data['errors'] != null) {
        final errors = data['errors'] as Map<String, dynamic>;
        final firstError = errors.values.first;
        final msg = firstError is List ? firstError.first : firstError;
        return ApiResponse.error(msg.toString());
      }
      return ApiResponse.error(data['message'] ?? 'Could not update profile.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  // ── Change email / Change number (Personal Information) ───────────

  /// Sends a 6-digit code to confirm a new email or mobile number ([type]
  /// 'email' or 'mobile'). Nothing changes until the code is entered
  /// (confirmContactChange). Sending the current number again verifies it.
  ///
  /// On success, data['sent_via'] ('email' or 'sms') and data['sent_to']
  /// say where the code went: when texts can't be sent, the code for a new
  /// number goes to the resident's email instead. A 429 carries
  /// data['retry_after'] (seconds).
  static Future<ApiResponse> requestContactChange({
    required String type,
    required String value,
  }) async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .post(
            Uri.parse('$baseUrl/profile/contact'),
            headers: headers,
            body: jsonEncode({'type': type, 'value': value}),
          )
          // Sending an email or a text can take a few seconds.
          .timeout(const Duration(seconds: 30));

      return _contactReply(response, 'Could not send the code.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// Checks the code and saves the new email or number. Saves the updated
  /// profile on this phone on success (data['citizen']).
  static Future<ApiResponse> confirmContactChange({
    required String type,
    required String code,
  }) async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .post(
            Uri.parse('$baseUrl/profile/contact/verify'),
            headers: headers,
            body: jsonEncode({'type': type, 'code': code}),
          )
          .timeout(const Duration(seconds: 15));

      final reply = await _contactReply(response, 'Could not check the code.');
      if (reply.success && reply.data['citizen'] is Map) {
        await saveUser(Map<String, dynamic>.from(reply.data['citizen']));
      }
      return reply;
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  static Future<ApiResponse> _contactReply(
    http.Response response,
    String fallback,
  ) async {
    // A server that doesn't have this yet answers 404 with a web page.
    if (response.statusCode == 404) {
      return ApiResponse.error(
        'Changing your email or number isn\'t available yet. Please try again later.',
        statusCode: 404,
      );
    }

    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}

    if (response.statusCode == 200) return ApiResponse.success(data);
    if (response.statusCode == 401) {
      final blocked = await _endLogin(response);
      if (blocked != null) return ApiResponse.error(blocked, statusCode: 401);
    }
    return ApiResponse.error(
      data['message']?.toString() ?? fallback,
      data: data,
      statusCode: response.statusCode,
    );
  }

  static Future<ApiResponse> getAlerts() async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .get(Uri.parse('$baseUrl/alerts'), headers: headers)
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        return ApiResponse.success(jsonDecode(response.body));
      }
      if (response.statusCode == 401) await _endLogin(response);
      return ApiResponse.error('Could not load alerts.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  static Future<void> updateFcmToken(String fcmToken) async {
    try {
      final headers = await _authHeaders();
      final response = await http.post(
        Uri.parse('$baseUrl/fcm-token'),
        headers: headers,
        body: jsonEncode({'fcm_token': fcmToken}),
      );
      debugPrint(
        'FCM token update -> status: ${response.statusCode}, body: ${response.body}',
      );
    } catch (e) {
      debugPrint('FCM token update FAILED: $e');
    }
  }

  // ── EVACUATION CENTERS ────────────────────────────────────────────
  // Public endpoint — no auth headers needed, guests can browse these too.

  static Future<ApiResponse> getEvacuationCenters() async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/evacuation-centers'), headers: _baseHeaders)
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        return ApiResponse.success(jsonDecode(response.body));
      }
      return ApiResponse.error('Could not load evacuation centers.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  // ── INCIDENTS ─────────────────────────────────────────────────────

  /// Report Emergency. Where it is comes from the phone's location, like
  /// SOS: [latitude] and [longitude] are required, and the server works out
  /// the street, barangay and nearest landmark from them
  /// (Api\IncidentController::store()). [location] is only sent if given —
  /// the app doesn't since item 49.
  ///
  /// Item 59: [landmark] is what the resident typed to find the spot
  /// ("beside the chapel, blue gate"); [locationAccuracy] is how close the
  /// GPS pin is in meters, and [locationAge] how many seconds old it is.
  static Future<ApiResponse> submitIncident({
    required String emergencyType,
    required String description,
    required List<File> photos,
    required double latitude,
    required double longitude,
    String? location,
    String? landmark,
    double? locationAccuracy,
    int? locationAge,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/incidents');
      final request = http.MultipartRequest('POST', uri);

      request.headers['Accept'] = 'application/json';
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';

      request.fields['emergency_type'] = emergencyType;
      if (location != null && location.trim().isNotEmpty) {
        request.fields['location'] = location.trim();
      }
      request.fields['description'] = description;
      request.fields['latitude'] = latitude.toString();
      request.fields['longitude'] = longitude.toString();
      if (landmark != null && landmark.trim().isNotEmpty) {
        request.fields['landmark'] = landmark.trim();
      }
      _addPinDetails(request, locationAccuracy, locationAge);

      for (final photo in photos) {
        request.files.add(
          await http.MultipartFile.fromPath('photos[]', photo.path),
        );
      }

      // Longer than a normal call: up to 5 photos are uploaded on mobile
      // data (they're shrunk first — see report_incident.dart).
      final streamed = await request.send().timeout(
        const Duration(seconds: 60),
      );
      final response = await http.Response.fromStream(streamed);
      final data = jsonDecode(response.body);

      if (response.statusCode == 201) {
        return ApiResponse.success(data);
      }
      if (response.statusCode == 401) {
        final blocked = await _endLogin(response);
        if (blocked != null) return ApiResponse.error(blocked, statusCode: 401);
      }
      if (response.statusCode == 403 && data['blocked'] == true) {
        return _blockedNumber(response);
      }
      if (data['errors'] != null) {
        final errors = data['errors'] as Map<String, dynamic>;
        final first = errors.values.first;
        final msg = first is List ? first.first : first;
        return ApiResponse.error(msg.toString());
      }
      return ApiResponse.error(data['message'] ?? 'Failed to submit report.');
    } on TimeoutException {
      // The report may have reached MDRRMO before the reply came back.
      // Sending it again within 2 minutes doesn't make a second one — the
      // server answers with the one it has (item 61).
      return ApiResponse.error(
        'The connection is slow, so we\'re not sure the report reached '
        'MDRRMO. Send it again — it won\'t be sent twice.',
      );
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  static Future<ApiResponse> getMyIncidents() async {
    try {
      final headers = await _authHeaders();
      final response = await http
          .get(Uri.parse('$baseUrl/incidents/mine'), headers: headers)
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        return ApiResponse.success(jsonDecode(response.body));
      }
      if (response.statusCode == 401) await _endLogin(response);
      return ApiResponse.error('Could not load reports.');
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  /// How close the GPS pin is (meters) and how old (seconds), for MDRRMO
  /// (item 59). Left out when the phone didn't say — Geolocator gives an
  /// accuracy of 0 when the phone can't tell.
  static void _addPinDetails(
    http.MultipartRequest request,
    double? accuracy,
    int? age,
  ) {
    if (accuracy != null && accuracy.isFinite && accuracy > 0) {
      request.fields['location_accuracy'] = accuracy.ceil().toString();
    }
    if (age != null && age >= 0) {
      request.fields['location_age'] = age.toString();
    }
  }

  /// SOS panic button — sends GPS coordinates and an optional photo.
  /// Deliberately lightweight (single photo, no min-count) since this
  /// needs to fire within the 3-second hold window.
  ///
  /// [emergencyType] is what the citizen picked on the SOS screen's new
  /// "Type of Emergency" dropdown before holding the button (Fire,
  /// Flood, Accident, etc., or their own text for "Other"). It's
  /// optional so the button still works if it's ever null (shouldn't
  /// happen from the current sos.dart, but keeps this call resilient).
  ///
  /// [guestName] / [guestMobile] are required by the server when there is
  /// no login (guest mode) — see Api\IncidentController::sos().
  ///
  /// [locationAccuracy] and [locationAge] (item 59): how close the GPS pin
  /// is in meters, and how many seconds old it is.
  static Future<ApiResponse> sendSOS({
    required double latitude,
    required double longitude,
    File? photo,
    String? emergencyType,
    String? guestName,
    String? guestMobile,
    double? locationAccuracy,
    int? locationAge,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/incidents/sos');
      final request = http.MultipartRequest('POST', uri);

      request.headers['Accept'] = 'application/json';
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';

      request.fields['latitude'] = latitude.toString();
      request.fields['longitude'] = longitude.toString();
      _addPinDetails(request, locationAccuracy, locationAge);
      if (emergencyType != null && emergencyType.trim().isNotEmpty) {
        request.fields['emergency_type'] = emergencyType.trim();
      }
      if (guestName != null && guestName.trim().isNotEmpty) {
        request.fields['guest_name'] = guestName.trim();
      }
      if (guestMobile != null && guestMobile.trim().isNotEmpty) {
        request.fields['guest_mobile'] = guestMobile.trim();
      }

      if (photo != null) {
        request.files.add(
          await http.MultipartFile.fromPath('photo', photo.path),
        );
      }

      // A bit longer than a normal call so a slow connection doesn't cut
      // the SOS off halfway — the photo is small (medium camera preset).
      final streamed = await request.send().timeout(
        const Duration(seconds: 30),
      );
      final response = await http.Response.fromStream(streamed);
      final data = jsonDecode(response.body);

      if (response.statusCode == 201) {
        return ApiResponse.success(data);
      }
      if (response.statusCode == 401) {
        final blocked = await _endLogin(response);
        if (blocked != null) return ApiResponse.error(blocked, statusCode: 401);
      }
      if (response.statusCode == 403 && data['blocked'] == true) {
        return _blockedNumber(response);
      }
      if (data['errors'] != null) {
        final errors = data['errors'] as Map<String, dynamic>;
        final first = errors.values.first;
        final msg = first is List ? first.first : first;
        return ApiResponse.error(msg.toString());
      }
      // Too many SOS alerts from this phone or account (item 61).
      if (response.statusCode == 429) {
        return ApiResponse.error(
          data['message'] ?? 'MDRRMO already has your SOS alerts.',
          statusCode: 429,
        );
      }
      return ApiResponse.error(data['message'] ?? 'Failed to send SOS.');
    } on TimeoutException {
      // The SOS may have reached MDRRMO before the reply came back. Sending
      // it again within 2 minutes doesn't make a second alarm — the server
      // answers with the SOS it has (item 61). 408: the SOS screen says
      // "may have been sent".
      return ApiResponse.error(
        'The connection is slow, so we\'re not sure the SOS reached MDRRMO. '
        'Send it again — MDRRMO won\'t get it twice.',
        statusCode: 408,
      );
    } catch (e) {
      return ApiResponse.error(_handleError(e));
    }
  }

  // ── LOGOUT ────────────────────────────────────────────────────────

  static Future<ApiResponse> logout() async {
    try {
      final headers = await _authHeaders();
      await http
          .post(Uri.parse('$baseUrl/logout'), headers: headers)
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Logging out works offline too — the saved login is removed below.
    }
    await clearSession();
    // This phone stops getting the logged-out resident's notifications.
    await unregisterFcmToken();
    return ApiResponse.success({});
  }

  // ── Error handler ─────────────────────────────────────────────────

  static String _handleError(dynamic e) {
    final msg = e.toString();
    if (msg.contains('SocketException') ||
        msg.contains('Connection refused') ||
        msg.contains('Failed host lookup') ||
        msg.contains('ClientException')) {
      return "Can't connect right now. Check your internet connection and try again.";
    }
    if (msg.contains('TimeoutException')) {
      return 'The connection is too slow right now. Please try again.';
    }
    return 'Something went wrong. Please try again.';
  }
}

// ── API Response wrapper ──────────────────────────────────────────────────────

class ApiResponse {
  final bool success;
  final dynamic data;
  final String? error;

  /// On an error: the server's HTTP status, when it was given — 401 means
  /// the login was rejected (getMe() and others), 403 from Log In, a
  /// report or an SOS means MDRRMO blocked the account or number. Null
  /// when the server couldn't be reached (no internet, timeout).
  final int? statusCode;

  ApiResponse._({
    required this.success,
    this.data,
    this.error,
    this.statusCode,
  });

  factory ApiResponse.success(dynamic data) =>
      ApiResponse._(success: true, data: data);

  factory ApiResponse.error(String message, {dynamic data, int? statusCode}) =>
      ApiResponse._(
        success: false,
        error: message,
        data: data,
        statusCode: statusCode,
      );
}
