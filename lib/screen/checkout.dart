import 'package:arunstore/theme/theme_colors.dart';
import 'package:arunstore/l10n/app_localization.dart';
import 'dart:async';
import 'dart:convert';
import 'package:arunstore/authmanager.dart';
import 'package:arunstore/config/app_env.dart';
import 'package:arunstore/model/cartmanager.dart';
import 'package:arunstore/screen/widgets/checkout_widgets.dart';
import 'package:arunstore/service/razorpay_service.dart';
import 'package:arunstore/service/pending_payment_service.dart';
import 'package:arunstore/service/order_history_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:razorpay_web/razorpay_web.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({
    super.key,
    this.createOrderUrl = RazorpayService.defaultCreateOrderUrl,
    this.verifyUrl = RazorpayService.defaultVerifyUrl,
    this.authToken,
    this.razorpayKeyId = AppEnv.razorpayKeyId,
    this.clearCartOnSuccess = true,
    this.successRedirectTo = '',
    this.onSuccess,
  });

  final String createOrderUrl;
  final String verifyUrl;
  final String? authToken;
  final String razorpayKeyId;
  final bool clearCartOnSuccess;
  final String successRedirectTo;
  final void Function(RazorpayPaymentVerification verification)? onSuccess;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final _formKey = GlobalKey<FormState>();
  final _cart = CartManager.instance;
  final _razorpay = Razorpay();
  final _checkoutIdempotency = RazorpayCheckoutIdempotency();
  final _money = NumberFormat.currency(locale: 'en_IN', symbol: 'INR ', decimalDigits: 0);

  final _fullNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _address1Controller = TextEditingController();
  final _address2Controller = TextEditingController();
  final _cityController = TextEditingController();
  final _stateController = TextEditingController();
  final _pincodeController = TextEditingController();
  final _countryController = TextEditingController(text: 'India');

  bool _isProcessing = false;
  bool _isPreparingOrder = false;
  bool _hasSavedShippingDetails = false;
  bool _editingShippingDetails = false;
  bool _showOrderConfirmation = false;
  String? _errorMessage;
  RazorpayPaymentVerification? _verification;
  RazorpayOrderResult? _preparedOrder;
  String? _preparedOrderSignature;
  String? _resolvedAuthToken;
  Timer? _debounce;
  PendingRazorpayPayment? _pendingPayment;
  bool _restoringPendingPayment = true;
  bool _isRecoveringPayment = false;
  String? _recoveryMessage;
  String? _knownUserId;
  String? _knownAuthToken;
  int _authGeneration = 0;
  bool _authLifecycleObserved = false;
  bool _completionHandled = false;
  bool _canAbandonPending = false;

  @override
  void initState() {
    super.initState();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handlePaymentSuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _handlePaymentError);
    _razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, _handleExternalWallet);
    AuthManager().addListener(_handleAuthChanged);

    for (final controller in _controllers) {
      controller.addListener(_schedulePreparation);
    }
    _cart.addListener(_schedulePreparation);
    _loadAuthToken();
    _loadSavedShippingDetails();
    _schedulePreparation();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _cart.removeListener(_schedulePreparation);
    AuthManager().removeListener(_handleAuthChanged);
    for (final controller in _controllers) {
      controller.removeListener(_schedulePreparation);
      controller.dispose();
    }
    _razorpay.clear();
    super.dispose();
  }

  List<TextEditingController> get _controllers => [
        _fullNameController,
        _phoneController,
        _address1Controller,
        _address2Controller,
        _cityController,
        _stateController,
        _pincodeController,
        _countryController,
      ];

  double get _subtotal => _cart.subTotal.toDouble();
  double get _shipping => _cart.total.toDouble() - _subtotal;
  double get _total => _cart.total.toDouble();

  bool get _hasRequiredCheckoutDetails =>
      _fullNameController.text.trim().isNotEmpty &&
      _phoneController.text.trim().isNotEmpty &&
      _address1Controller.text.trim().isNotEmpty &&
      _cityController.text.trim().isNotEmpty &&
      _stateController.text.trim().isNotEmpty &&
      _pincodeController.text.trim().isNotEmpty &&
      _countryController.text.trim().isNotEmpty;

  bool get _hasPaymentPrerequisites =>
      _cart.items.isNotEmpty &&
      widget.razorpayKeyId.trim().isNotEmpty &&
      (_effectiveAuthToken?.isNotEmpty ?? false);

  String? get _currentUserId {
    final id = AuthManager().currentUser?.id.trim();
    return id == null || id.isEmpty ? null : id;
  }

  bool get _hasRazorpayKey => widget.razorpayKeyId.trim().isNotEmpty;
  bool get _hasAuthToken => _effectiveAuthToken?.isNotEmpty ?? false;

  bool get _canAttemptPayment => _hasPaymentPrerequisites && _hasRequiredCheckoutDetails;

  String? get _effectiveAuthToken =>
      _authLifecycleObserved
          ? AuthManager().token
          : (widget.authToken ?? _resolvedAuthToken ?? AuthManager().token);

  List<Map<String, dynamic>> get _cartItemsPayload => _cart.items
      .map(
        (item) => {
          'id': item.product.id,
          'name': item.product.name,
          'price': item.product.price,
          'quantity': item.quantity,
          'image': item.product.imageUrl,
          'category': item.product.category,
        },
      )
      .toList();

  Map<String, dynamic> get _shippingPayload => buildShippingPayload(
        fullName: _fullNameController.text.trim(),
        phone: _phoneController.text.trim(),
        addressLine1: _address1Controller.text.trim(),
        addressLine2: _address2Controller.text.trim(),
        city: _cityController.text.trim(),
        state: _stateController.text.trim(),
        pincode: _pincodeController.text.trim(),
        country: _countryController.text.trim(),
      );

  Future<String?> _resolveAuthToken() async {
    final token = _effectiveAuthToken;
    if (token != null && token.isNotEmpty) return token;

    final prefs = await SharedPreferences.getInstance();
    final values = [prefs.getString('token'), prefs.getString('auth_token')];
    for (final value in values) {
      final clean = value?.trim();
      if (clean != null && clean.isNotEmpty) return clean;
    }
    return null;
  }

  Future<void> _loadAuthToken() async {
    final token = await _resolveAuthToken();
    if (!mounted) return;

    setState(() {
      _resolvedAuthToken = token;
      _knownAuthToken = AuthManager().token;
    });

    await _restorePendingPayment();
    _schedulePreparation();
  }

  Future<void> _handleAuthChanged() async {
    final auth = AuthManager();
    final userId = _currentUserId;
    final authToken = auth.token;
    if (_authLifecycleObserved && userId == _knownUserId && authToken == _knownAuthToken) return;
    _authLifecycleObserved = true;
    _authGeneration++;
    _knownUserId = userId;
    _knownAuthToken = authToken;
    if (!mounted) return;
    setState(() {
      _resolvedAuthToken = authToken;
      _pendingPayment = null;
      _recoveryMessage = null;
      _canAbandonPending = false;
      _restoringPendingPayment = true;
      _isRecoveringPayment = false;
      _isProcessing = false;
      _isPreparingOrder = false;
      _preparedOrder = null;
      _preparedOrderSignature = null;
      _verification = null;
      _showOrderConfirmation = false;
      _completionHandled = false;
    });
    await _restorePendingPayment();
    _schedulePreparation();
  }

  Future<void> _restorePendingPayment() async {
    final userId = _currentUserId;
    final generation = _authGeneration;
    _knownUserId = userId;
    if (userId == null) {
      if (mounted) setState(() => _restoringPendingPayment = false);
      return;
    }
    try {
      final pending = await PendingPaymentStorage.loadForUser(userId);
      if (!mounted || !_isCurrentSession(generation, userId)) return;
      setState(() {
        _pendingPayment = pending;
        _restoringPendingPayment = false;
      });
      if (pending != null) {
        await _recoverPendingPayment();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _restoringPendingPayment = false;
        _recoveryMessage = 'Unable to restore the pending payment. Please try again.';
      });
      if (kDebugMode) print('Checkout: Pending payment restore failed: $error');
    }
  }

  String? get _shippingStorageKey {
    final user = AuthManager().currentUser;
    final identity = user?.id.isNotEmpty == true ? user!.id : user?.phone;
    if (identity == null || identity.trim().isEmpty) return null;
    return 'checkout_shipping_${identity.trim()}';
  }

  Future<void> _loadSavedShippingDetails() async {
    final key = _shippingStorageKey;
    final user = AuthManager().currentUser;
    if (key == null || user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) {
        _fullNameController.text = user.name;
        _phoneController.text = user.phone ?? '';
        return;
      }
      final details = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (!mounted) return;
      _fullNameController.text = details['fullName']?.toString() ?? user.name;
      _phoneController.text = details['phone']?.toString() ?? user.phone ?? '';
      _address1Controller.text = details['addressLine1']?.toString() ?? '';
      _address2Controller.text = details['addressLine2']?.toString() ?? '';
      _cityController.text = details['city']?.toString() ?? '';
      _stateController.text = details['state']?.toString() ?? '';
      _pincodeController.text = details['pincode']?.toString() ?? '';
      _countryController.text = details['country']?.toString() ?? 'India';
      setState(() {
        _hasSavedShippingDetails = _hasRequiredCheckoutDetails;
        _editingShippingDetails = !_hasSavedShippingDetails;
      });
      _schedulePreparation();
    } catch (error) {
      if (kDebugMode) print('Checkout: Could not load saved shipping details: $error');
    }
  }

  Future<void> _saveShippingDetails() async {
    final key = _shippingStorageKey;
    if (key == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode({
      'fullName': _fullNameController.text.trim(),
      'phone': _phoneController.text.trim(),
      'addressLine1': _address1Controller.text.trim(),
      'addressLine2': _address2Controller.text.trim(),
      'city': _cityController.text.trim(),
      'state': _stateController.text.trim(),
      'pincode': _pincodeController.text.trim(),
      'country': _countryController.text.trim(),
    }));
    if (!mounted) return;
    setState(() {
      _hasSavedShippingDetails = true;
      _editingShippingDetails = false;
    });
  }

  bool _readyToPrepare() {
    return _canAttemptPayment;
  }

  String _signature() => [
        _total.toStringAsFixed(2),
        _fullNameController.text.trim(),
        _phoneController.text.trim(),
        _address1Controller.text.trim(),
        _address2Controller.text.trim(),
        _cityController.text.trim(),
        _stateController.text.trim(),
        _pincodeController.text.trim(),
        _countryController.text.trim(),
        _effectiveAuthToken ?? '',
      ].join('|');

  void _schedulePreparation() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _prepareOrderIfNeeded();
    });
  }

  Future<void> _prepareOrderIfNeeded() async {
    if (_restoringPendingPayment || _pendingPayment != null) return;
    if (!_readyToPrepare()) {
      if (kDebugMode) {
        print('Checkout: _readyToPrepare() returned false');
        print('  - hasPaymentPrerequisites: $_hasPaymentPrerequisites');
        print('  - hasAuthToken: $_hasAuthToken');
        print('  - hasRazorpayKey: $_hasRazorpayKey');
        print('  - hasRequiredDetails: $_hasRequiredCheckoutDetails');
      }
      if (!mounted) return;
      setState(() {
        _preparedOrder = null;
        _preparedOrderSignature = null;
      });
      _checkoutIdempotency.reset();
      return;
    }

    final signature = _signature();
    final generation = _authGeneration;
    final userId = _currentUserId;
    if (_preparedOrder != null && _preparedOrderSignature == signature) return;
    if (_isPreparingOrder) return;
    final idempotencyKey = _checkoutIdempotency.keyFor(signature);

    setState(() {
      _isPreparingOrder = true;
      _errorMessage = null;
    });

    try {
      final token = await _resolveAuthToken();
      if (token == null || token.isEmpty) {
        throw Exception('Not authenticated. Please log in again before paying.');
      }

      final order = await RazorpayService.createOrder(
        endpoint: widget.createOrderUrl,
        idempotencyKey: idempotencyKey,
        amount: (_total * 100).round(),
        currency: 'INR',
        cartItems: _cartItemsPayload,
        shippingDetails: _shippingPayload,
        authToken: token,
      );

      if (!_isCurrentSession(generation, userId, token)) return;
      if (userId == null) {
        throw Exception('Unable to identify the authenticated customer.');
      }
      await PendingPaymentStorage.save(PendingRazorpayPayment(
        userId: userId,
        razorpayOrderId: order.orderId,
        idempotencyKey: idempotencyKey,
        checkoutFingerprint: signature,
        amount: order.amount,
        currency: order.currency,
        createdAt: DateTime.now().toUtc(),
      ));

      if (!mounted) return;
      if (!_isCurrentSession(generation, userId, token)) return;
      setState(() {
        _preparedOrder = order;
        _preparedOrderSignature = signature;
        _isPreparingOrder = false;
      });
    } catch (error) {
      if (kDebugMode) {
        print('Checkout: Order preparation failed: $error');
      }
      if (!mounted) return;
      setState(() {
        _preparedOrder = null;
        _preparedOrderSignature = signature;
        _isPreparingOrder = false;
        _errorMessage = 'We couldn’t prepare your payment. Please try again.';
      });
    }
  }

  Future<void> _startPayment() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _verification = null;
    });

    if ((!_hasSavedShippingDetails || _editingShippingDetails) &&
        !_formKey.currentState!.validate()) {
      setState(() => _errorMessage = 'Please fix the highlighted fields.');
      return;
    }

    final token = await _resolveAuthToken();
    if (token == null || token.isEmpty) {
      setState(() => _errorMessage = 'Not authenticated. Please log in again before paying.');
      return;
    }

    if (_pendingPayment != null || _restoringPendingPayment) {
      setState(() => _recoveryMessage = 'A previous payment still needs to be checked.');
      return;
    }

    if (_preparedOrder == null || _preparedOrderSignature != _signature()) {
      await _prepareOrderIfNeeded();
    }
    if (_preparedOrder == null) {
      if (kDebugMode) {
        print('Checkout: Prepared order is null after preparation attempt');
      }
      setState(() => _errorMessage = 'Your payment is taking longer than expected. Please try again.');
      return;
    }

    if (kDebugMode) {
      print('Checkout: Opening Razorpay with key: ${widget.razorpayKeyId.substring(0, 6)}...');
      print('Checkout: Order ID: ${_preparedOrder!.orderId}');
      print('Checkout: Amount: ${_preparedOrder!.amount}');
    }

    setState(() => _isProcessing = true);

    try {
      _razorpay.open({
        'key': widget.razorpayKeyId,
        'amount': _preparedOrder!.amount,
        'currency': _preparedOrder!.currency,
        'name': 'Arun Store',
        'description': 'E-commerce checkout',
        'order_id': _preparedOrder!.orderId,
        'prefill': {
          'name': _fullNameController.text.trim(),
          'contact': _phoneController.text.trim(),
        },
        'notes': {
          'customer_name': _fullNameController.text.trim(),
          'shipping_city': _cityController.text.trim(),
          'shipping_state': _stateController.text.trim(),
          'shipping_pincode': _pincodeController.text.trim(),
        },
         'theme': {'color': '#0f172a'},
        'retry': {'enabled': true, 'max_count': 2},
      });

      Future.delayed(const Duration(seconds: 30), () {
        if (mounted && _isProcessing) {
          setState(() {
            _isProcessing = false;
            _errorMessage = 'Payment wasn’t completed. Please try again.';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: AppText('Payment timed out. Please try again.')),
          );
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = 'We couldn’t open the payment window. Please try again.';
      });
    }
  }

  Future<void> _handlePaymentSuccess(PaymentSuccessResponse response) async {
    if (!mounted) return;

    try {
      final pending = _pendingPayment;
      final userId = _currentUserId;
      final token = await _resolveAuthToken();
      final generation = _authGeneration;
      if (pending == null || userId == null || pending.userId != userId ||
          pending.razorpayOrderId != response.orderId || token == null || token.isEmpty) {
        throw Exception('Payment does not match the pending checkout.');
      }
      final persistedPayment = pending.copyWith(
        paymentVerified: false,
        paymentId: response.paymentId,
        signature: response.signature,
      );
      await PendingPaymentStorage.save(persistedPayment);
      if (!_isCurrentSession(generation, userId, token)) return;
      if (mounted) setState(() => _pendingPayment = persistedPayment);

      final verification = await RazorpayService.verifyPayment(
        endpoint: widget.verifyUrl,
        authToken: token,
        payload: {
          'razorpay_order_id': response.orderId,
          'razorpay_payment_id': response.paymentId,
          'razorpay_signature': response.signature,
          'amount': (_total * 100).round(),
          'currency': 'INR',
          'customer': _shippingPayload['customer'],
          'shippingAddress': _shippingPayload['shippingAddress'],
          'cartItems': _cartItemsPayload,
        },
      );

      if (!mounted) return;
      if (!_isCurrentSession(generation, userId, token)) return;
      setState(() {
        _verification = verification;
        _isProcessing = false;
        _errorMessage = verification.success
            ? null
            : 'We couldn’t confirm your payment. If money was deducted, please contact us before trying again.';
      });

      if (!verification.success) return;
      final confirmedPayment = persistedPayment.copyWith(paymentVerified: true);
      await PendingPaymentStorage.save(confirmedPayment);
      if (!_isCurrentSession(generation, userId, token)) return;
      if (mounted) setState(() => _pendingPayment = confirmedPayment);
      await _completeConfirmedPayment(
        verification,
        generation: generation,
        userId: userId,
        token: token,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _errorMessage = 'We couldn’t confirm your payment. If money was deducted, please contact us before trying again.';
      });
    }
  }

  Future<void> _recoverPendingPayment() async {
    final pending = _pendingPayment;
    final token = await _resolveAuthToken();
    final userId = _currentUserId;
    final generation = _authGeneration;
    if (pending == null || token == null || token.isEmpty || _isRecoveringPayment) return;
    if (!mounted) return;
    setState(() {
      _isRecoveringPayment = true;
      _recoveryMessage = 'Checking your previous payment...';
    });
    try {
      final status = await RazorpayService.getPaymentStatus(
        razorpayOrderId: pending.razorpayOrderId,
        authToken: token,
      );
      if (!_isCurrentSession(generation, userId, token)) return;
      if (status.creationStatus == 'failed' || status.creationStatus == 'expired') {
        throw const RazorpayApiException('This payment attempt has expired or failed.');
      }
      final recovery = await RazorpayService.recoverPayment(
        razorpayOrderId: pending.razorpayOrderId,
        authToken: token,
      );
      if (!_isCurrentSession(generation, userId, token)) return;
      if (!recovery.recovered) throw const RazorpayApiException('Payment is not confirmed yet.', retryable: true);
      await _completeConfirmedPayment(
        null,
        generation: generation,
        userId: userId,
        token: token,
      );
    } on RazorpayApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _recoveryMessage = error.retryable
            ? 'Your payment is still being checked. You can try recovery again.'
            : error.message;
        _canAbandonPending = _isConfirmedNoCapturedPayment(error);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _recoveryMessage = 'Network error while checking payment. Your payment is still protected.');
      if (kDebugMode) print('Checkout: Pending payment recovery failed: $error');
    } finally {
      if (mounted) setState(() => _isRecoveringPayment = false);
    }
  }

  Future<void> _abandonPendingPayment() async {
    if (_isRecoveringPayment) return;
    final pending = _pendingPayment;
    final userId = _currentUserId;
    final generation = _authGeneration;
    if (pending == null || userId == null || !_canAbandonPending) return;
    setState(() {
      _isRecoveringPayment = true;
      _recoveryMessage = 'Checking with the payment server...';
    });
    try {
      final token = await _resolveAuthToken();
      if (token == null || token.isEmpty) {
        throw const RazorpayApiException('You are no longer signed in.', retryable: false);
      }
      final result = await RazorpayService.abandonPayment(
        razorpayOrderId: pending.razorpayOrderId,
        authToken: token,
      );
      if (!_isCurrentSession(generation, userId, token)) return;
      if (result.status == 'captured' && result.recovered) {
        final verification = RazorpayPaymentVerification(
          success: true,
          message: 'Payment recovered successfully.',
          raw: result.raw,
        );
        await _completeConfirmedPayment(
          verification,
          generation: generation,
          userId: userId,
          token: token,
        );
        return;
      }
      if (result.status == 'abandoned' && result.abandoned) {
        await PendingPaymentStorage.clearForUser(userId);
        _checkoutIdempotency.reset();
        if (!mounted || !_isCurrentSession(generation, userId, token)) return;
        setState(() {
          _pendingPayment = null;
          _preparedOrder = null;
          _preparedOrderSignature = null;
          _canAbandonPending = false;
          _recoveryMessage = 'The failed payment was safely abandoned. You can start a new checkout.';
        });
        _schedulePreparation();
        return;
      }
      throw const RazorpayApiException('Payment status is pending or unknown.', retryable: true);
    } on RazorpayApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _canAbandonPending = true;
        _recoveryMessage = error.retryable
            ? 'Payment status is still uncertain. Your payment remains protected; try again.'
            : error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _canAbandonPending = true;
        _recoveryMessage = 'Network error while checking payment. Your payment is still protected; try again.';
      });
      if (kDebugMode) print('Checkout: Pending payment abandonment request failed: $error');
    } finally {
      if (mounted) setState(() => _isRecoveringPayment = false);
    }
  }

  Future<void> _completeConfirmedPayment(
    RazorpayPaymentVerification? verification, {
    required int generation,
    required String? userId,
    required String token,
  }) async {
    if (_completionHandled) return;
    if (!_isCurrentSession(generation, userId, token) || userId == null ||
        (_pendingPayment != null && _pendingPayment!.userId != userId)) return;
    _completionHandled = true;
    await PendingPaymentStorage.clearForUser(userId);
    if (!mounted) return;
    setState(() {
      _pendingPayment = null;
      _recoveryMessage = null;
      _canAbandonPending = false;
      _showOrderConfirmation = true;
      _isProcessing = false;
    });
    try {
      await _saveShippingDetails();
    } catch (error) {
      if (kDebugMode) print('Checkout: Could not save shipping details: $error');
    }
    if (!_isCurrentSession(generation, userId, token)) return;
    await _cart.loadFromBackend();
    if (!_isCurrentSession(generation, userId, token)) return;
    await OrderHistoryService.instance.fetchOrders(authToken: token);
    if (verification != null) widget.onSuccess?.call(verification);
    if (widget.successRedirectTo.isNotEmpty && mounted) {
      Navigator.of(context).pushReplacementNamed(widget.successRedirectTo);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('Order placed successfully.')),
      );
    }
  }

  bool _isCurrentSession(int generation, String? userId, [String? token]) {
    if (!mounted || generation != _authGeneration || userId != _currentUserId) return false;
    if (token != null && token != _effectiveAuthToken) return false;
    return true;
  }

  bool _isConfirmedNoCapturedPayment(RazorpayApiException error) {
    return error.statusCode == 409 &&
        error.message.toLowerCase().contains('no captured payment');
  }

  void _handlePaymentError(PaymentFailureResponse response) {
    if (kDebugMode) {
      print('Checkout: Payment error - code: ${response.code}, message: ${response.message}');
    }
    if (!mounted) return;
    final wasCanceled = response.code == 2;
    setState(() {
      _isProcessing = false;
      _errorMessage = wasCanceled ? 'Payment canceled.' : 'Payment failed. Please try again.';
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: AppText(wasCanceled ? 'Payment canceled.' : 'Payment failed.'),
    ));
  }

  void _handleExternalWallet(ExternalWalletResponse response) {
    if (!mounted) return;
    setState(() {
      _isProcessing = false;
      _errorMessage = 'External wallet selected: ${response.walletName}.';
    });
  }

  String? _requiredValidator(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required.';
    return null;
  }

  String? _phoneValidator(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Phone number is required.';
    return RegExp(r'^[0-9+\-\s]{8,15}$').hasMatch(text)
        ? null
        : 'Enter a valid phone number.';
  }

  String? _pincodeValidator(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'PIN code is required.';
    return RegExp(r'^[0-9]{4,10}$').hasMatch(text)
        ? null
        : 'Enter a valid PIN code.';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _cart,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: context.appBackground(const Color(0xFFF4F7FB)),
          appBar: AppBar(
            title: const AppText('Checkout'),
            backgroundColor: context.appSurface(Colors.white),
            foregroundColor: context.appForeground(const Color(0xFF0F172A)),
            elevation: 0,
          ),
          body: SingleChildScrollView(
            child: Container(
              decoration:  BoxDecoration(
                gradient: LinearGradient(
                  colors: context.appGradient([Color(0xFFF4F7FB), Color(0xFFE8EEF7)]),
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                       
                        if (_showOrderConfirmation) ...[
                          const SizedBox(height: 16),
                          CheckoutNoticeBanner(
                            message: 'Order placed successfully. Thank you!',
                            color: const Color(0xFFDCFCE7),
                            textColor: const Color(0xFF166534),
                            borderColor: const Color(0xFF86EFAC),
                          ),
                        ],
                        if (_pendingPayment != null || _isRecoveringPayment || _recoveryMessage != null) ...[
                          const SizedBox(height: 16),
                          _pendingPaymentNotice(),
                        ],
                        const SizedBox(height: 16),
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final wide = constraints.maxWidth >= 960;
                            if (wide) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(flex: 3, child: _shippingCard()),
                                  const SizedBox(width: 20),
                                  Expanded(flex: 2, child: _summaryCard()),
                                ],
                              );
                            }
                            return Column(
                              children: [
                                _shippingCard(),
                                const SizedBox(height: 20),
                                _summaryCard(),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

 
  Widget _shippingCard() {
    return CheckoutSectionCard(
      title: 'Shipping details',
      subtitle: _hasSavedShippingDetails && !_editingShippingDetails
          ? 'Using your saved delivery address.'
          : 'Enter the address where we should deliver your order.',
      child: _hasSavedShippingDetails && !_editingShippingDetails
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_fullNameController.text}  •  ${_phoneController.text}'),
                const SizedBox(height: 6),
                Text([
                  _address1Controller.text,
                  _address2Controller.text,
                  _cityController.text,
                  _stateController.text,
                  _pincodeController.text,
                  _countryController.text,
                ].where((part) => part.trim().isNotEmpty).join(', ')),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() => _editingShippingDetails = true),
                    child: const AppText('Change address'),
                  ),
                ),
                _paymentButton(),
              ],
            )
          : CheckoutShippingForm(
        formKey: _formKey,
        fullNameController: _fullNameController,
        phoneController: _phoneController,
        address1Controller: _address1Controller,
        address2Controller: _address2Controller,
        cityController: _cityController,
        stateController: _stateController,
        pincodeController: _pincodeController,
        countryController: _countryController,
        onPayPressed: _startPayment,
        formatTotal: _formatMoney,
        total: _total,
        isProcessing: _isProcessing,
        isPreparingOrder: _isPreparingOrder,
        isOrderReady: _preparedOrder != null,
        canAttemptPayment: _canAttemptPayment,
        hasRequiredDetails: _hasRequiredCheckoutDetails,
        hasPaymentPrerequisites: _hasPaymentPrerequisites,
        hasRazorpayKey: _hasRazorpayKey,
        hasAuthToken: _hasAuthToken,
        requiredValidator: _requiredValidator,
        phoneValidator: _phoneValidator,
        pincodeValidator: _pincodeValidator,
      ),
    );
  }

  Widget _pendingPaymentNotice() {
    final message = _isRecoveringPayment
        ? 'Checking your previous payment...'
        : (_recoveryMessage ?? 'A previous payment still needs confirmation.');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        CheckoutNoticeBanner(
          message: message,
          color: const Color(0xFFFFF7ED),
          textColor: const Color(0xFF9A3412),
          borderColor: const Color(0xFFFDBA74),
        ),
        if (!_isRecoveringPayment)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _recoverPendingPayment,
                child: const AppText('Check payment'),
              ),
              if (_canAbandonPending)
                TextButton(
                  onPressed: _abandonPendingPayment,
                  child: const AppText('Abandon failed payment'),
                ),
            ],
          ),
      ],
    );
  }

  Widget _paymentButton() => SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: (_isProcessing || _isPreparingOrder || _isRecoveringPayment ||
                  _restoringPendingPayment || _pendingPayment != null || !_canAttemptPayment)
              ? null
              : _startPayment,
          child: AppText(_isProcessing
              ? 'Processing payment...'
              : (_isRecoveringPayment || _restoringPendingPayment || _pendingPayment != null)
                  ? 'Recover previous payment'
              : _isPreparingOrder
                  ? 'Preparing payment...'
                  : !_hasAuthToken
                      ? 'Log in to continue'
                      : !_hasRazorpayKey
                          ? 'Payments unavailable'
                          : _preparedOrder == null
                              ? 'Prepare payment'
                              : 'Pay now - ${_formatMoney(_total)}'),
        ),
      );

  Widget _summaryCard() {
    return CheckoutSectionCard(
      title: 'Order summary',
      subtitle: 'Review the items and totals before paying.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CheckoutCartItemList(
            isEmpty: _cart.items.isEmpty,
            emptyMessage: 'Your cart is empty. Add products to continue.',
            children: _cart.items
                .map(
                  (item) => Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: CheckoutCartItemTile(
                      imageUrl: item.product.imageUrl,
                      name: item.product.name ?? 'Unnamed product',
                      quantity: item.quantity,
                      priceText: _money.format((item.product.price ?? 0) * item.quantity),
                    ),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 12),
          PriceRow(label: 'Subtotal', value: _subtotal, formatter: _formatMoney),
          PriceRow(label: 'Shipping', value: _shipping, formatter: _formatMoney),
          const Divider(height: 28),
          PriceRow(label: 'Total', value: _total, formatter: _formatMoney, bold: true),
        ],
      ),
    );
  }

  String _formatMoney(num value) => _money.format(value);
}
