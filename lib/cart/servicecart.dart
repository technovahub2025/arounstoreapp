import 'dart:convert';

import 'package:arunstore/config/app_env.dart';
import 'package:http/http.dart' as http;

class CartApiException implements Exception {
  final int statusCode;
  final String message;

  const CartApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

/// The single backend client used by CartManager.
class CartService {
  const CartService._();

  static const _timeout = Duration(seconds: 15);

  static Future<Map<String, dynamic>> getCart({required String authToken}) async {
    final response = await http
        .get(Uri.parse(AppEnv.cartBaseUrl), headers: _headers(authToken))
        .timeout(_timeout);
    return _cartResponse(response);
  }

  static Future<Map<String, dynamic>> addProduct({
    required String productId,
    required int quantity,
    required String authToken,
  }) async {
    final response = await http
        .post(
          Uri.parse(AppEnv.cartBaseUrl),
          headers: _headers(authToken),
          body: jsonEncode({'productId': productId, 'quantity': quantity}),
        )
        .timeout(_timeout);
    return _cartResponse(response);
  }

  static Future<Map<String, dynamic>> updateQuantity({
    required String productId,
    required int quantity,
    required String authToken,
  }) async {
    final response = await http
        .put(
          Uri.parse(AppEnv.cartBaseUrl),
          headers: _headers(authToken),
          body: jsonEncode({'productId': productId, 'quantity': quantity}),
        )
        .timeout(_timeout);
    return _cartResponse(response);
  }

  static Future<Map<String, dynamic>> removeProduct({
    required String productId,
    required String authToken,
  }) async {
    final response = await http
        .delete(
          Uri.parse('${AppEnv.cartBaseUrl}/$productId'),
          headers: _headers(authToken),
        )
        .timeout(_timeout);
    return _cartResponse(response);
  }

  static Future<void> clearCart({required String authToken}) async {
    final response = await http
        .delete(Uri.parse(AppEnv.cartBaseUrl), headers: _headers(authToken))
        .timeout(_timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw CartApiException(
        response.statusCode,
        _message(response, 'Could not clear your cart.'),
      );
    }
  }

  static Map<String, String> _headers(String authToken) {
    final token = authToken.replaceFirst(RegExp(r'^Bearer\s+'), '').trim();
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  static Map<String, dynamic> _cartResponse(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw CartApiException(
        response.statusCode,
        _message(response, 'Could not update your cart.'),
      );
    }
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Fall through to the consistent API error below.
    }
    throw const CartApiException(502, 'The cart response was invalid.');
  }

  static String _message(http.Response response, String fallback) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        return (decoded['message'] ?? decoded['error'] ?? fallback).toString();
      }
    } catch (_) {
      if (response.body.trim().isNotEmpty) return response.body.trim();
    }
    return fallback;
  }
}
