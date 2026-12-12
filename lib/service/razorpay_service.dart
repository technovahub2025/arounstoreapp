import 'dart:convert';
import 'dart:math';

import 'package:arunstore/config/app_env.dart';
import 'package:arunstore/service/razorpay_http_client.dart';
import 'package:http/http.dart' as http;

class RazorpayOrderResult {
  final String orderId;
  final int amount;
  final String currency;
  final Map<String, dynamic> raw;

  const RazorpayOrderResult({
    required this.orderId,
    required this.amount,
    required this.currency,
    required this.raw,
  });

  factory RazorpayOrderResult.fromResponse(Map<String, dynamic> response) {
    final order = _extractOrderMap(response);
    final orderId = _readFirstString(
      order,
      response,
      keys: const [
        'id',
        'order_id',
        'orderId',
        'razorpay_order_id',
        'razorpayOrderId',
      ],
    ) ??
        '';
    final amount = _readFirstInt(
      order,
      response,
      keys: const ['amount', 'order_amount', 'orderAmount', 'total'],
      defaultValue: 0,
    );
    final currency = _readFirstString(
      order,
      response,
      keys: const ['currency', 'order_currency', 'orderCurrency'],
      defaultValue: 'INR',
    ) ??
        'INR';

    if (orderId.isEmpty) {
      throw FormatException(
        'Backend response did not include a Razorpay order id. '
        'Response: ${jsonEncode(response)}',
      );
    }

    if (!orderId.startsWith('order_')) {
      throw FormatException(
        'Backend returned "$orderId" instead of a Razorpay order ID. '
        'Create the order with Razorpay Orders API and return its id '
        '(it should start with "order_").',
      );
    }

    return RazorpayOrderResult(
      orderId: orderId,
      amount: amount,
      currency: currency,
      raw: response,
    );
  }
}

class RazorpayPaymentVerification {
  final bool success;
  final String message;
  final Map<String, dynamic> raw;

  const RazorpayPaymentVerification({
    required this.success,
    required this.message,
    required this.raw,
  });

  factory RazorpayPaymentVerification.fromResponse(Map<String, dynamic> response) {
    final success = response['success'] == true ||
        response['verified'] == true ||
        response['status'] == 'success';
    final message = (response['message'] ?? response['status'] ?? 'Payment verification completed.')
        .toString();

    return RazorpayPaymentVerification(
      success: success,
      message: message,
      raw: response,
    );
  }
}

class RazorpayPaymentStatus {
  final String razorpayOrderId;
  final String creationStatus;
  final bool paymentVerified;
  final String? paymentId;
  final String? cartCleanupStatus;

  const RazorpayPaymentStatus({
    required this.razorpayOrderId,
    required this.creationStatus,
    required this.paymentVerified,
    this.paymentId,
    this.cartCleanupStatus,
  });

  factory RazorpayPaymentStatus.fromResponse(Map<String, dynamic> response) {
    return RazorpayPaymentStatus(
      razorpayOrderId: response['razorpayOrderId']?.toString() ?? '',
      creationStatus: response['creationStatus']?.toString() ?? 'unknown',
      paymentVerified: response['paymentVerified'] == true,
      paymentId: response['paymentId']?.toString(),
      cartCleanupStatus: response['cartCleanupStatus']?.toString(),
    );
  }
}

class RazorpayPaymentRecovery {
  final bool recovered;
  final String? orderId;
  final String? paymentId;

  const RazorpayPaymentRecovery({
    required this.recovered,
    this.orderId,
    this.paymentId,
  });

  factory RazorpayPaymentRecovery.fromResponse(Map<String, dynamic> response) {
    return RazorpayPaymentRecovery(
      recovered: response['success'] == true && response['recovered'] == true,
      orderId: response['orderId']?.toString(),
      paymentId: _readPaymentId(response['payment']),
    );
  }

  static String? _readPaymentId(dynamic value) => value is Map ? value['id']?.toString() : null;
}

class RazorpayPaymentAbandonment {
  final String status;
  final bool abandoned;
  final bool recovered;
  final String? orderId;
  final String? paymentId;
  final Map<String, dynamic> raw;

  const RazorpayPaymentAbandonment({
    required this.status,
    required this.abandoned,
    required this.recovered,
    required this.raw,
    this.orderId,
    this.paymentId,
  });

  factory RazorpayPaymentAbandonment.fromResponse(Map<String, dynamic> response) {
    final payment = response['payment'];
    return RazorpayPaymentAbandonment(
      status: response['status']?.toString() ?? 'unknown',
      abandoned: response['abandoned'] == true,
      recovered: response['recovered'] == true,
      orderId: response['orderId']?.toString(),
      paymentId: payment is Map ? payment['id']?.toString() : null,
      raw: response,
    );
  }
}

class RazorpayApiException implements Exception {
  final String message;
  final int? statusCode;
  final bool retryable;

  const RazorpayApiException(this.message, {this.statusCode, this.retryable = false});

  @override
  String toString() => message;
}

class RazorpayCheckoutIdempotency {
  String? _signature;
  String? _key;

  String keyFor(String checkoutSignature) {
    if (_key == null || _signature != checkoutSignature) {
      _signature = checkoutSignature;
      _key = _newIdempotencyKey();
    }
    return _key!;
  }

  void reset() {
    _signature = null;
    _key = null;
  }
}

String _newIdempotencyKey() {
  final random = Random.secure();
  final suffix = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  return 'checkout_${DateTime.now().microsecondsSinceEpoch}_$suffix';
}

Map<String, dynamic> _extractOrderMap(Map<String, dynamic> response) {
  final order = response['order'];
  if (order is Map<String, dynamic>) return order;

  final data = response['data'];
  if (data is Map<String, dynamic>) {
    final nestedOrder = data['order'];
    if (nestedOrder is Map<String, dynamic>) return nestedOrder;
  }

  return response;
}

String? _readFirstString(
  Map<String, dynamic> primary,
  Map<String, dynamic> secondary, {
  required List<String> keys,
  String? defaultValue,
}) {
  final primaryValue = _findNestedValue(primary, keys);
  if (primaryValue != null && primaryValue.toString().trim().isNotEmpty) {
    return primaryValue.toString();
  }

  final secondaryValue = _findNestedValue(secondary, keys);
  if (secondaryValue != null && secondaryValue.toString().trim().isNotEmpty) {
    return secondaryValue.toString();
  }

  return defaultValue;
}

int _readFirstInt(
  Map<String, dynamic> primary,
  Map<String, dynamic> secondary, {
  required List<String> keys,
  required int defaultValue,
}) {
  final candidates = <dynamic>[
    _findNestedValue(primary, keys),
    _findNestedValue(secondary, keys),
  ];

  for (final candidate in candidates) {
    if (candidate == null) continue;
    if (candidate is int) return candidate;
    if (candidate is num) return candidate.round();
    final parsed = int.tryParse(candidate.toString());
    if (parsed != null) return parsed;
  }

  return defaultValue;
}

dynamic _findNestedValue(dynamic node, List<String> keys) {
  if (node is Map) {
    for (final key in keys) {
      if (node.containsKey(key)) {
        final value = node[key];
        if (value != null) return value;
      }
    }

    for (final value in node.values) {
      final nested = _findNestedValue(value, keys);
      if (nested != null) return nested;
    }
  } else if (node is List) {
    for (final value in node) {
      final nested = _findNestedValue(value, keys);
      if (nested != null) return nested;
    }
  }

  return null;
}

class RazorpayService {
  const RazorpayService._();

  static const String paymentBaseUrl = AppEnv.paymentBaseUrl;
  static const String defaultCreateOrderUrl = '$paymentBaseUrl/create-order';
  static const String defaultVerifyUrl = '$paymentBaseUrl/verify';
  static const String defaultStatusUrl = '$paymentBaseUrl/status';
  static const String defaultRecoveryUrl = '$paymentBaseUrl/recover';
  static const String defaultAbandonUrl = '$paymentBaseUrl/abandon';

  static Map<String, String> _headers({String? authToken}) {
    final rawToken = authToken?.replaceFirst(RegExp(r'^Bearer\s+'), '') ?? '';
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (rawToken.isNotEmpty) 'Authorization': 'Bearer $rawToken',
      if (rawToken.isNotEmpty) 'x-access-token': rawToken,
    };
  }

  static Future<RazorpayOrderResult> createOrder({
    required String endpoint,
    required String idempotencyKey,
    required int amount,
    required String currency,
    required List<Map<String, dynamic>> cartItems,
    required Map<String, dynamic> shippingDetails,
    String? authToken,
    bool withCredentials = true,
  }) async {
    final payload = jsonEncode({
      'idempotencyKey': idempotencyKey,
      'amount': amount,
      'currency': currency,
      'cartItems': cartItems,
      'shippingDetails': shippingDetails,
    });

    final endpoints = _candidateCreateOrderEndpoints(endpoint);
    Object? lastError;

    for (final candidate in endpoints) {
      final client = createRazorpayHttpClient(withCredentials: withCredentials);
      try {
        final response = await client.post(
          Uri.parse(candidate),
          headers: {
            ..._headers(authToken: authToken),
            'Idempotency-Key': idempotencyKey,
          },
          body: payload,
        );

        final decoded = _decodeJson(response);
        if (response.statusCode >= 200 && response.statusCode < 300) {
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('Invalid order response received from backend.');
          }

          return RazorpayOrderResult.fromResponse(decoded);
        }

        lastError = _extractErrorMessage(
          decoded,
          response.statusCode,
          'Failed to create payment order',
        );

        if (response.statusCode != 404) {
          break;
        }
      } finally {
        client.close();
      }

    }

    throw Exception(lastError ?? 'Failed to create payment order');
  }

  static Future<RazorpayPaymentVerification> verifyPayment({
    required String endpoint,
    required Map<String, dynamic> payload,
    String? authToken,
    bool withCredentials = true,
  }) async {
    final client = createRazorpayHttpClient(withCredentials: withCredentials);
    try {
      final response = await client.post(
        Uri.parse(endpoint),
        headers: _headers(authToken: authToken),
        body: jsonEncode(payload),
      );

      final decoded = _decodeJson(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(_extractErrorMessage(decoded, response.statusCode, 'Failed to verify payment'));
      }

      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid verification response received from backend.');
      }

      return RazorpayPaymentVerification.fromResponse(decoded);
    } finally {
      client.close();
    }
  }

  static Future<RazorpayPaymentStatus> getPaymentStatus({
    String endpoint = defaultStatusUrl,
    required String razorpayOrderId,
    String? authToken,
    bool withCredentials = true,
  }) async {
    final client = createRazorpayHttpClient(withCredentials: withCredentials);
    try {
      final response = await client.get(
        _orderEndpoint(endpoint, razorpayOrderId),
        headers: _headers(authToken: authToken),
      );
      final decoded = _decodeJson(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _apiException(decoded, response.statusCode, 'Unable to retrieve payment status');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid payment status response received from backend.');
      }
      return RazorpayPaymentStatus.fromResponse(decoded);
    } finally {
      client.close();
    }
  }

  static Future<RazorpayPaymentRecovery> recoverPayment({
    String endpoint = defaultRecoveryUrl,
    required String razorpayOrderId,
    String? authToken,
    bool withCredentials = true,
  }) async {
    final client = createRazorpayHttpClient(withCredentials: withCredentials);
    try {
      final response = await client.post(
        _orderEndpoint(endpoint, razorpayOrderId),
        headers: _headers(authToken: authToken),
      );
      final decoded = _decodeJson(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _apiException(decoded, response.statusCode, 'Unable to recover payment');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid payment recovery response received from backend.');
      }
      final result = RazorpayPaymentRecovery.fromResponse(decoded);
      if (!result.recovered) {
        throw const RazorpayApiException('Payment recovery was not confirmed.');
      }
      return result;
    } finally {
      client.close();
    }
  }

  static Future<RazorpayPaymentAbandonment> abandonPayment({
    String endpoint = defaultAbandonUrl,
    required String razorpayOrderId,
    String? authToken,
    bool withCredentials = true,
  }) async {
    final client = createRazorpayHttpClient(withCredentials: withCredentials);
    try {
      final response = await client.post(
        _orderEndpoint(endpoint, razorpayOrderId),
        headers: _headers(authToken: authToken),
      );
      final decoded = _decodeJson(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _apiException(decoded, response.statusCode, 'Unable to abandon payment');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid payment abandonment response received from backend.');
      }
      final result = RazorpayPaymentAbandonment.fromResponse(decoded);
      if (result.status != 'abandoned' && result.status != 'captured') {
        throw const RazorpayApiException('Payment status is pending or unknown.', retryable: true);
      }
      return result;
    } finally {
      client.close();
    }
  }

  static dynamic _decodeJson(http.Response response) {
    try {
      return jsonDecode(response.body);
    } catch (_) {
      return response.body;
    }
  }

  static String _extractErrorMessage(dynamic decoded, int statusCode, String fallback) {
    if (decoded is Map<String, dynamic>) {
      return (decoded['message'] ?? decoded['error'] ?? fallback).toString();
    }

    if (decoded is String && decoded.trim().isNotEmpty) {
      return decoded;
    }

    return '$fallback ($statusCode)';
  }

  static RazorpayApiException _apiException(dynamic decoded, int statusCode, String fallback) {
    final message = _extractErrorMessage(decoded, statusCode, fallback);
    final retryable = decoded is Map<String, dynamic>
        ? decoded['retryable'] == true
        : statusCode >= 500;
    return RazorpayApiException(message, statusCode: statusCode, retryable: retryable);
  }

  static Uri _orderEndpoint(String endpoint, String orderId) =>
      Uri.parse('${endpoint.replaceFirst(RegExp(r'/*$'), '')}/${Uri.encodeComponent(orderId)}');
}

List<String> _candidateCreateOrderEndpoints(String endpoint) {
  final candidates = <String>[endpoint];

  try {
    final uri = Uri.parse(endpoint);
    final path = uri.path;

    if (path.endsWith('/create-order')) {
      candidates.add(uri.replace(path: path.replaceFirst('/create-order', '')).toString());
    } else if (path.endsWith('/payment')) {
      candidates.add(uri.replace(path: '$path/create-order').toString());
    }
  } catch (_) {
    if (endpoint.endsWith('/create-order')) {
      candidates.add(endpoint.replaceFirst('/create-order', ''));
    } else if (endpoint.endsWith('/payment')) {
      candidates.add('$endpoint/create-order');
    }
  }

  return candidates.toSet().toList();
}

Map<String, dynamic> buildShippingPayload({
  required String fullName,
  required String phone,
  required String addressLine1,
  required String addressLine2,
  required String city,
  required String state,
  required String pincode,
  required String country,
}) {
  return {
    'customer': {
      'name': fullName,
      'contact': phone,
    },
    'shippingAddress': {
      'line1': addressLine1,
      'line2': addressLine2,
      'city': city,
      'state': state,
      'pincode': pincode,
      'country': country,
    },
  };
}
