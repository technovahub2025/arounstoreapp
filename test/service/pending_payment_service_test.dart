import 'package:arunstore/service/pending_payment_service.dart';
import 'package:arunstore/service/razorpay_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const payment = PendingRazorpayPayment(
    userId: 'user-a',
    razorpayOrderId: 'order_123',
    idempotencyKey: 'checkout_key_a',
    checkoutFingerprint: 'fingerprint-a',
    amount: 10000,
    currency: 'INR',
    createdAt: DateTime.utc(2026, 1, 1),
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('persists and restores a pending payment for the same user', () async {
    await PendingPaymentStorage.save(payment);

    final restored = await PendingPaymentStorage.loadForUser('user-a');

    expect(restored?.razorpayOrderId, 'order_123');
    expect(restored?.idempotencyKey, 'checkout_key_a');
    expect(restored?.paymentVerified, isFalse);
  });

  test('does not restore another user payment', () async {
    await PendingPaymentStorage.save(payment);

    expect(await PendingPaymentStorage.loadForUser('user-b'), isNull);
  });

  test('clearing one user pending payment does not affect another user', () async {
    await PendingPaymentStorage.save(payment);
    await PendingPaymentStorage.save(const PendingRazorpayPayment(
      userId: 'user-b',
      razorpayOrderId: 'order_456',
      idempotencyKey: 'checkout_key_b',
      checkoutFingerprint: 'fingerprint-b',
      amount: 20000,
      currency: 'INR',
      createdAt: DateTime.utc(2026, 1, 1),
    ));

    await PendingPaymentStorage.clearForUser('user-a');

    expect(await PendingPaymentStorage.loadForUser('user-a'), isNull);
    expect((await PendingPaymentStorage.loadForUser('user-b'))?.razorpayOrderId, 'order_456');
  });

  test('payment callback data is persisted without changing idempotency data', () async {
    final callbackPayment = payment.copyWith(
      paymentId: 'pay_123',
      signature: 'signature',
    );
    await PendingPaymentStorage.save(callbackPayment);

    final restored = await PendingPaymentStorage.loadForUser('user-a');
    expect(restored?.idempotencyKey, payment.idempotencyKey);
    expect(restored?.paymentId, 'pay_123');
    expect(restored?.signature, 'signature');
  });

  test('backend recovery response requires both success and recovered', () {
    final result = RazorpayPaymentRecovery.fromResponse({
      'success': true,
      'recovered': true,
      'orderId': 'db-order',
      'payment': {'id': 'pay_123'},
    });

    expect(result.recovered, isTrue);
    expect(result.orderId, 'db-order');
    expect(result.paymentId, 'pay_123');
  });

  test('backend abandonment responses distinguish abandoned and captured', () {
    final abandoned = RazorpayPaymentAbandonment.fromResponse({
      'success': true,
      'status': 'abandoned',
      'abandoned': true,
    });
    final captured = RazorpayPaymentAbandonment.fromResponse({
      'success': true,
      'status': 'captured',
      'recovered': true,
      'orderId': 'db-order',
      'payment': {'id': 'pay_123'},
    });

    expect(abandoned.abandoned, isTrue);
    expect(abandoned.recovered, isFalse);
    expect(captured.status, 'captured');
    expect(captured.recovered, isTrue);
    expect(captured.paymentId, 'pay_123');
  });

  test('retryable backend errors are represented distinctly', () {
    const error = RazorpayApiException('Still pending', statusCode: 409, retryable: true);

    expect(error.retryable, isTrue);
    expect(error.statusCode, 409);
  });

  test('payment attempt status is parsed without trusting local state', () {
    final statuses = [
      RazorpayPaymentStatus.fromResponse({
        'razorpayOrderId': 'order_123',
        'creationStatus': 'ready',
        'paymentVerified': false,
      }),
      RazorpayPaymentStatus.fromResponse({
        'razorpayOrderId': 'order_123',
        'creationStatus': 'expired',
        'paymentVerified': false,
      }),
      RazorpayPaymentStatus.fromResponse({
        'razorpayOrderId': 'order_123',
        'creationStatus': 'ready',
        'paymentVerified': true,
      }),
    ];

    expect(statuses[0].paymentVerified, isFalse);
    expect(statuses[1].creationStatus, 'expired');
    expect(statuses[2].paymentVerified, isTrue);
  });
}
