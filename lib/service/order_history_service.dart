import 'dart:convert';

import 'package:arunstore/config/app_env.dart';
import 'package:arunstore/model/cartmodel.dart';
import 'package:arunstore/model/categoriesmodel.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class CompletedOrder {
  final String orderId;
  final String? razorpayOrderId;
  final String? paymentId;
  final String? paymentMethod;
  final String customerName;
  final List<CartItem> items;
  final double total;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final bool paymentSuccessful;
  final String paymentStatus;
  final String orderStatus;

  const CompletedOrder({
    required this.orderId,
    this.razorpayOrderId,
    this.paymentId,
    this.paymentMethod,
    required this.customerName,
    required this.items,
    required this.total,
    this.createdAt,
    this.updatedAt,
    this.paymentSuccessful = true,
    this.paymentStatus = 'pending',
    this.orderStatus = 'Pending',
  });

  factory CompletedOrder.fromJson(Map<String, dynamic> json) {
    final payment = _map(json['payment']);
    final shipping = _map(json['shipping']);
    final rawItems = json['items'];
    final items = rawItems is List
        ? rawItems.whereType<Map>().map((item) {
            final itemMap = Map<String, dynamic>.from(item);
            final image = _string(itemMap['image']);
            final price = _number(itemMap['price']) ?? 0;
            final productId = _string(itemMap['product']);
            final name = _string(itemMap['name']) ?? 'Unnamed product';
            final product = Product(
              id: productId,
              name: name,
              price: price,
              images: image == null ? const [] : [image],
            );
            return CartItem(
              product: product,
              quantity: (_number(itemMap['quantity']) ?? 1).toInt(),
            );
          }).toList()
        : <CartItem>[];

    final paymentStatus = _string(payment['status']) ?? 'pending';
    return CompletedOrder(
      orderId: _string(json['_id']) ?? '',
      razorpayOrderId: _string(json['razorpayOrderId']),
      paymentId: _string(payment['transactionId']),
      paymentMethod: _string(payment['method']),
      customerName: [
        _string(shipping['firstName']),
        _string(shipping['lastName']),
      ].whereType<String>().where((part) => part.isNotEmpty).join(' '),
      items: items,
      total: _number(json['totalPrice']) ?? 0,
      createdAt: _date(json['createdAt']),
      updatedAt: _date(json['updatedAt']),
      paymentSuccessful: paymentStatus.toLowerCase() == 'paid',
      paymentStatus: paymentStatus,
      orderStatus: _string(json['status']) ?? 'Pending',
    );
  }

  static Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  static String? _string(dynamic value) {
    final result = value?.toString().trim();
    return result == null || result.isEmpty ? null : result;
  }

  static double? _number(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  static DateTime? _date(dynamic value) => DateTime.tryParse(value?.toString() ?? '');
}

class OrderHistoryService extends ChangeNotifier {
  OrderHistoryService._();

  static final OrderHistoryService instance = OrderHistoryService._();

  final List<CompletedOrder> _orders = [];
  int _requestVersion = 0;
  bool _isLoading = false;
  String? _errorMessage;
  bool _authenticationExpired = false;

  List<CompletedOrder> get orders => List.unmodifiable(_orders);
  CompletedOrder? get latestOrder => _orders.isEmpty ? null : _orders.first;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  bool get authenticationExpired => _authenticationExpired;

  Future<void> fetchOrders({required String? authToken}) async {
    final token = authToken?.replaceFirst(RegExp(r'^Bearer\s+'), '').trim() ?? '';
    final requestVersion = ++_requestVersion;
    _orders.clear();
    _errorMessage = null;
    _authenticationExpired = false;

    if (token.isEmpty) {
      _errorMessage = 'Please log in to view your orders.';
      notifyListeners();
      return;
    }

    _isLoading = true;
    notifyListeners();
    try {
      final response = await http.get(
        Uri.parse('${AppEnv.ordersBaseUrl}/my'),
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Bearer $token',
        },
      );
      if (requestVersion != _requestVersion) return;

      if (response.statusCode == 401 || response.statusCode == 403) {
        _authenticationExpired = true;
        _errorMessage = 'Your session has expired. Please log in again.';
      } else if (response.statusCode < 200 || response.statusCode >= 300) {
        _errorMessage = _responseMessage(response, 'Could not load your orders.');
      } else {
        final decoded = jsonDecode(response.body);
        if (decoded is! List) {
          throw const FormatException('Invalid order history response.');
        }
        _orders
          ..clear()
          ..addAll(decoded.whereType<Map>().map(
                (order) => CompletedOrder.fromJson(Map<String, dynamic>.from(order)),
              ));
      }
    } on FormatException catch (error) {
      if (requestVersion == _requestVersion) _errorMessage = error.message;
    } catch (_) {
      if (requestVersion == _requestVersion) {
        _errorMessage = 'Unable to load orders. Check your connection and try again.';
      }
    } finally {
      if (requestVersion == _requestVersion) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  void replaceOrder(CompletedOrder order) {
    final index = _orders.indexWhere((item) => item.orderId == order.orderId);
    if (index == -1) {
      _orders.insert(0, order);
    } else {
      _orders[index] = order;
    }
    notifyListeners();
  }

  void clear() {
    ++_requestVersion;
    _orders.clear();
    _isLoading = false;
    _errorMessage = null;
    _authenticationExpired = false;
    notifyListeners();
  }

  static String _responseMessage(http.Response response, String fallback) {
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
