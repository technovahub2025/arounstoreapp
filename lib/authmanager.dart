import 'dart:async';
import 'dart:convert';

import 'package:arunstore/model/cartmanager.dart';
import 'package:arunstore/model/model/rolechoose.dart';
import 'package:arunstore/service/order_history_service.dart';
import 'package:arunstore/service/push_notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

enum _ProfileValidation { valid, invalid, unavailable }

class AuthManager with ChangeNotifier {
  static final AuthManager _instance = AuthManager._internal();

  factory AuthManager() => _instance;

  AuthManager._internal();

  static const String baseUrl =
      'https://aroun-shopping-website-5nnj.onrender.com/api/auth';
  static const Duration _requestTimeout = Duration(seconds: 15);

  User? _currentUser;
  String? _token;
  bool _initialized = false;
  bool _sessionValidationUnavailable = false;
  Future<void>? _logoutRequest;

  bool get isInitialized => _initialized;
  User? get currentUser => _currentUser;
  bool get isAdmin => _currentUser?.isAdmin ?? false;
  String? get token => _token;
  bool get sessionValidationUnavailable => _sessionValidationUnavailable;

  bool get isLoggedIn =>
      _initialized && _currentUser != null && (_token?.isNotEmpty ?? false);

  Future<Map<String, dynamic>> login(String phone, String password) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'phone': phone, 'password': password}),
          )
          .timeout(_requestTimeout);
      final data = _decodeMap(response);

      if (response.statusCode != 200) {
        return _failure(_message(data, 'Login failed.'));
      }

      final userData = _nestedMap(data, 'user');
      final token = _readToken(data, userData);
      if (token == null) return _failure('No authentication token received.');

      _token = token;
      _sessionValidationUnavailable = false;
      _currentUser = _userFromData(userData, token: token);
      OrderHistoryService.instance.clear();
      CartManager.instance.setAuthToken(token);
      await _saveToStorage();
      notifyListeners();
      return {
        'success': true,
        'message': _message(data, 'Login successful'),
        'user': _currentUser,
        'token': token,
      };
    } on TimeoutException {
      return _failure('Request timed out. Please try again.');
    } on http.ClientException {
      return _failure('Network error. Please check your connection.');
    } catch (_) {
      return _failure('Unexpected server response. Please try again.');
    }
  }

  Future<Map<String, dynamic>> register(
    String name,
    String phone,
    String password,
    String role, {
    String? email,
  }) async {
    try {
      final body = <String, dynamic>{
        'name': name,
        'phone': phone,
        'password': password,
        'role': role,
      };
      if (email != null && email.trim().isNotEmpty) body['email'] = email.trim();

      final response = await http
          .post(
            Uri.parse('$baseUrl/register'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(_requestTimeout);
      final data = _decodeMap(response);

      if (response.statusCode != 201 && response.statusCode != 200) {
        return _failure(_message(data, 'Registration failed.'));
      }

      final userData = _nestedMap(data, 'user');
      final token = _readToken(data, userData);
      if (token == null) {
        return {
          'success': false,
          'registrationCompleted': true,
          'message': 'Registration successful. Please sign in.',
        };
      }

      _token = token;
      _sessionValidationUnavailable = false;
      _currentUser = _userFromData(
        userData,
        token: token,
        fallbackName: name,
        fallbackPhone: phone,
        fallbackRole: role,
      );
      OrderHistoryService.instance.clear();
      CartManager.instance.setAuthToken(token);
      await _saveToStorage();
      notifyListeners();
      return {
        'success': true,
        'message': _message(data, 'Registration successful'),
        'user': _currentUser,
        'token': token,
      };
    } on TimeoutException {
      return _failure('Request timed out. Please try again.');
    } on http.ClientException {
      return _failure('Network error. Please check your connection.');
    } catch (_) {
      return _failure('Unexpected server response. Please try again.');
    }
  }

  Future<void> fetchUserProfile() async {
    final token = _token;
    if (token == null || token.isEmpty) return;

    final result = await _validateToken(token);
    if (result.$1 == _ProfileValidation.valid && result.$2 != null) {
      _currentUser = result.$2;
      _sessionValidationUnavailable = false;
      CartManager.instance.setAuthToken(token);
      await _saveToStorage();
      notifyListeners();
    } else if (result.$1 == _ProfileValidation.invalid) {
      await logout();
    } else {
      _sessionValidationUnavailable = true;
    }
  }

  Future<void> logout() async {
    // Local state is cleared from the user's point of view immediately.
    // Server and push cleanup are best effort and never block offline logout.
    if (_logoutRequest != null) return;

    final token = _token;
    _currentUser = null;
    _token = null;
    _sessionValidationUnavailable = false;
    OrderHistoryService.instance.clear();
    CartManager.instance.setAuthToken(null);
    notifyListeners();
    await _clearStorage();

    if (token != null && token.isNotEmpty) {
      final request = _sendBackendLogout(token);
      _logoutRequest = request;
      unawaited(request.whenComplete(() {
        if (identical(_logoutRequest, request)) _logoutRequest = null;
      }));
    }
    unawaited(PushNotificationService.instance.unregister(token));
  }

  Future<void> initialize() async {
    if (_initialized) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final savedToken = prefs.getString('token') ?? prefs.getString('auth_token');
      final userJson = prefs.getString('user') ?? _legacyUserJson(prefs);

      CartManager.instance.clearLocalCart();
      OrderHistoryService.instance.clear();

      if (savedToken == null || savedToken.isEmpty || userJson == null) {
        _currentUser = null;
        _token = null;
      } else {
        final savedUser = _decodeJsonMap(userJson);
        if (savedUser == null) {
          _currentUser = null;
          _token = null;
          await _clearStorage();
        } else {
          _token = savedToken;
          _currentUser = _userFromData(savedUser, token: savedToken);
          final result = await _validateToken(savedToken);
          if (result.$1 == _ProfileValidation.valid && result.$2 != null) {
            _currentUser = result.$2;
            CartManager.instance.setAuthToken(savedToken);
          } else if (result.$1 == _ProfileValidation.invalid) {
            _currentUser = null;
            _token = null;
            OrderHistoryService.instance.clear();
            CartManager.instance.setAuthToken(null);
            await _clearStorage();
          } else {
            // Keep the session on a temporary outage, but wait for validation
            // before loading user-owned cart data.
            _sessionValidationUnavailable = true;
          }
        }
      }
    } catch (_) {
      _currentUser = null;
      _token = null;
      CartManager.instance.setAuthToken(null);
    } finally {
      _initialized = true;
      notifyListeners();
    }
  }

  Future<(_ProfileValidation, User?)> _validateToken(String token) async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/me'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
          )
          .timeout(_requestTimeout);
      if (response.statusCode == 401 ||
          response.statusCode == 403 ||
          response.statusCode == 404) {
        return (_ProfileValidation.invalid, null);
      }
      if (response.statusCode != 200) {
        return (_ProfileValidation.unavailable, null);
      }
      final data = _decodeMap(response);
      final userData = _nestedMap(data, 'user');
      if (userData.isEmpty) return (_ProfileValidation.unavailable, null);
      return (_ProfileValidation.valid, _userFromData(userData, token: token));
    } on TimeoutException {
      return (_ProfileValidation.unavailable, null);
    } on http.ClientException {
      return (_ProfileValidation.unavailable, null);
    } catch (_) {
      return (_ProfileValidation.unavailable, null);
    }
  }

  Future<void> _sendBackendLogout(String token) async {
    try {
      await http
          .post(
            Uri.parse('$baseUrl/logout'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(_requestTimeout);
    } catch (_) {
      // Local logout is already complete if the server is unavailable.
    }
  }

  User _userFromData(
    Map<String, dynamic> data, {
    required String token,
    String fallbackName = '',
    String fallbackPhone = '',
    String fallbackRole = 'user',
  }) {
    return User(
      id: '${data['id'] ?? data['_id'] ?? ''}',
      name: '${data['name'] ?? data['firstName'] ?? fallbackName}',
      phone: '${data['phone'] ?? fallbackPhone}',
      role: '${data['role'] ?? fallbackRole}',
      token: token,
    );
  }

  Map<String, dynamic> _decodeMap(http.Response response) =>
      _decodeJsonMap(response.body) ?? <String, dynamic>{};

  Map<String, dynamic>? _decodeJsonMap(String value) {
    try {
      final decoded = jsonDecode(value);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _nestedMap(Map<String, dynamic> data, String key) {
    final value = data[key];
    return value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
  }

  String? _readToken(Map<String, dynamic> data, Map<String, dynamic> user) {
    final value = data['token'] ?? user['token'];
    return value is String && value.isNotEmpty ? value : null;
  }

  String _message(Map<String, dynamic> data, String fallback) {
    final message = data['message'];
    return message is String && message.trim().isNotEmpty ? message : fallback;
  }

  Map<String, dynamic> _failure(String message) =>
      {'success': false, 'message': message};

  Future<void> _saveToStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_currentUser != null) {
        await prefs.setString(
          'user',
          jsonEncode({
            'id': _currentUser!.id,
            'name': _currentUser!.name,
            'phone': _currentUser!.phone,
            'role': _currentUser!.role,
          }),
        );
      }
      if (_token?.isNotEmpty ?? false) {
        await prefs.setString('token', _token!);
        // Keep the legacy key readable by older checkout/admin code while
        // AuthManager remains the only active authentication owner.
        await prefs.setString('auth_token', _token!);
      }
    } catch (_) {
      // Process-local authentication remains usable if persistence fails.
    }
  }

  Future<void> _clearStorage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('user');
      await prefs.remove('token');
      await prefs.remove('auth_token');
      await prefs.remove('user_id');
      await prefs.remove('user_name');
      await prefs.remove('user_phone');
      await prefs.remove('user_role');
    } catch (_) {
      // In-memory state has already been cleared.
    }
  }

  String? _legacyUserJson(SharedPreferences prefs) {
    final id = prefs.getString('user_id');
    final name = prefs.getString('user_name');
    final phone = prefs.getString('user_phone');
    final role = prefs.getString('user_role');
    if ([id, name, phone, role].every((value) => value == null)) return null;
    return jsonEncode({
      'id': id ?? '',
      'name': name ?? '',
      'phone': phone ?? '',
      'role': role ?? 'user',
    });
  }
}
