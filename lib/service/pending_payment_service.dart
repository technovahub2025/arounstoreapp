import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class PendingRazorpayPayment {
  final String userId;
  final String razorpayOrderId;
  final String idempotencyKey;
  final String checkoutFingerprint;
  final int amount;
  final String currency;
  final DateTime createdAt;
  final bool paymentVerified;
  final String? paymentId;
  final String? signature;

  const PendingRazorpayPayment({
    required this.userId,
    required this.razorpayOrderId,
    required this.idempotencyKey,
    required this.checkoutFingerprint,
    required this.amount,
    required this.currency,
    required this.createdAt,
    this.paymentVerified = false,
    this.paymentId,
    this.signature,
  });

  PendingRazorpayPayment copyWith({
    bool? paymentVerified,
    String? paymentId,
    String? signature,
  }) {
    return PendingRazorpayPayment(
      userId: userId,
      razorpayOrderId: razorpayOrderId,
      idempotencyKey: idempotencyKey,
      checkoutFingerprint: checkoutFingerprint,
      amount: amount,
      currency: currency,
      createdAt: createdAt,
      paymentVerified: paymentVerified ?? this.paymentVerified,
      paymentId: paymentId ?? this.paymentId,
      signature: signature ?? this.signature,
    );
  }

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'razorpayOrderId': razorpayOrderId,
        'idempotencyKey': idempotencyKey,
        'checkoutFingerprint': checkoutFingerprint,
        'amount': amount,
        'currency': currency,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'paymentVerified': paymentVerified,
        if (paymentId != null) 'paymentId': paymentId,
        if (signature != null) 'signature': signature,
      };

  factory PendingRazorpayPayment.fromJson(Map<String, dynamic> json) {
    final userId = json['userId']?.toString().trim() ?? '';
    final orderId = json['razorpayOrderId']?.toString().trim() ?? '';
    final key = json['idempotencyKey']?.toString().trim() ?? '';
    final fingerprint = json['checkoutFingerprint']?.toString() ?? '';
    final amount = int.tryParse(json['amount']?.toString() ?? '') ?? 0;
    final currency = json['currency']?.toString().trim() ?? '';
    final createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? '');
    if (userId.isEmpty || orderId.isEmpty || key.isEmpty || fingerprint.isEmpty ||
        amount <= 0 || currency.isEmpty || createdAt == null) {
      throw const FormatException('Invalid pending payment record.');
    }
    return PendingRazorpayPayment(
      userId: userId,
      razorpayOrderId: orderId,
      idempotencyKey: key,
      checkoutFingerprint: fingerprint,
      amount: amount,
      currency: currency,
      createdAt: createdAt,
      paymentVerified: json['paymentVerified'] == true,
      paymentId: json['paymentId']?.toString(),
      signature: json['signature']?.toString(),
    );
  }
}

class PendingPaymentStorage {
  const PendingPaymentStorage._();

  static const _keyPrefix = 'pending_razorpay_payment_';

  static String _keyFor(String userId) => '$_keyPrefix${userId.trim()}';

  static Future<void> save(PendingRazorpayPayment payment) async {
    final userId = payment.userId.trim();
    if (userId.isEmpty) throw const StateError('Cannot persist payment without a user ID.');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFor(userId), jsonEncode(payment.toJson()));
  }

  static Future<PendingRazorpayPayment?> loadForUser(String userId) async {
    final cleanUserId = userId.trim();
    if (cleanUserId.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyFor(cleanUserId));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FormatException('Invalid pending payment JSON.');
      final payment = PendingRazorpayPayment.fromJson(Map<String, dynamic>.from(decoded));
      return payment.userId == cleanUserId ? payment : null;
    } catch (_) {
      await prefs.remove(_keyFor(cleanUserId));
      return null;
    }
  }

  static Future<void> clearForUser(String userId) async {
    final cleanUserId = userId.trim();
    if (cleanUserId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyFor(cleanUserId));
  }
}
