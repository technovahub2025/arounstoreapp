import 'dart:async';

import 'package:arunstore/cart/servicecart.dart';
import 'package:arunstore/model/cartmodel.dart';
import 'package:arunstore/model/categoriesmodel.dart';
import 'package:flutter/foundation.dart';

class CartManager extends ChangeNotifier {
  CartManager._();

  static final CartManager instance = CartManager._();

  final List<CartItem> _items = [];
  final Set<String> _pendingProductIds = {};
  String? _authToken;
  String? _errorMessage;
  bool _authenticationExpired = false;
  bool _isLoading = false;
  int _sessionVersion = 0;

  List<CartItem> get items => List.unmodifiable(_items);
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  bool get authenticationExpired => _authenticationExpired;

  void setAuthToken(String? token, {bool load = true}) {
    final cleanToken = token?.replaceFirst(RegExp(r'^Bearer\s+'), '').trim();
    if (_authToken == cleanToken) return;

    _sessionVersion++;
    _authToken = cleanToken == null || cleanToken.isEmpty ? null : cleanToken;
    _pendingProductIds.clear();
    _items.clear();
    _errorMessage = null;
    _authenticationExpired = false;
    _isLoading = false;
    notifyListeners();

    if (_authToken != null && load) {
      unawaited(loadFromBackend());
    }
  }

  Future<void> loadFromBackend() async {
    final token = _authToken;
    final version = ++_sessionVersion;
    _items.clear();
    _errorMessage = null;
    _authenticationExpired = false;
    if (token == null || token.isEmpty) {
      _isLoading = false;
      notifyListeners();
      return;
    }

    _isLoading = true;
    notifyListeners();
    try {
      final response = await CartService.getCart(authToken: token);
      if (version != _sessionVersion || token != _authToken) return;
      _replaceFromBackend(response);
    } on CartApiException catch (error) {
      if (version == _sessionVersion) {
        _authenticationExpired = error.statusCode == 401 || error.statusCode == 403;
        _errorMessage = _authenticationExpired
            ? 'Your session has expired. Please log in again.'
            : error.message;
      }
    } catch (_) {
      if (version == _sessionVersion) {
        _errorMessage = 'Unable to load your cart. Check your connection and try again.';
      }
    } finally {
      if (version == _sessionVersion) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> retryLoad() => loadFromBackend();

  CartItem? getCartItem(Product product) {
    final index = _items.indexWhere((item) => item.product.id == product.id);
    return index >= 0 ? _items[index] : null;
  }

  void addProduct(Product product, {int quantity = 1}) {
    _addProduct(product, quantity);
  }

  void addProductWithQuantity(Product product, int quantity) {
    _addProduct(product, quantity);
  }

  void _addProduct(Product product, int quantity) {
    if (quantity <= 0) {
      _errorMessage = 'Quantity must be greater than zero.';
      notifyListeners();
      return;
    }
    final productId = _requireProductId(product);
    if (productId == null || !_beginMutation(productId)) return;
    final authToken = _authToken;

    final before = _copyItems();
    final index = _items.indexWhere((item) => item.product.id == productId);
    if (index >= 0) {
      _items[index].quantity += quantity;
    } else {
      _items.add(CartItem(product: product, quantity: quantity));
    }
    notifyListeners();
    unawaited(_syncMutation(
      productId,
      before,
      () => CartService.addProduct(
        productId: productId,
        quantity: quantity,
        authToken: authToken!,
      ),
    ));
  }

  void increase(Product product) {
    final item = getCartItem(product);
    if (item == null) return;
    updateQuantity(product, item.quantity + 1);
  }

  void decrease(Product product) {
    final item = getCartItem(product);
    if (item == null) return;
    updateQuantity(product, item.quantity - 1);
  }

  void updateQuantity(Product product, int newQuantity) {
    if (newQuantity < 0) {
      _errorMessage = 'Quantity cannot be negative.';
      notifyListeners();
      return;
    }
    final productId = _requireProductId(product);
    if (productId == null || !_beginMutation(productId)) return;
    final authToken = _authToken;

    final before = _copyItems();
    final index = _items.indexWhere((item) => item.product.id == productId);
    if (newQuantity == 0) {
      if (index >= 0) _items.removeAt(index);
    } else if (index >= 0) {
      _items[index].quantity = newQuantity;
    } else {
      _items.add(CartItem(product: product, quantity: newQuantity));
    }
    notifyListeners();

    final request = newQuantity == 0
        ? () => CartService.removeProduct(
              productId: productId,
              authToken: authToken!,
            )
        : () => CartService.updateQuantity(
              productId: productId,
              quantity: newQuantity,
              authToken: authToken!,
            );
    unawaited(_syncMutation(productId, before, request));
  }

  void remove(Product product) => updateQuantity(product, 0);

  bool isProductInCart(Product product) =>
      _items.any((item) => item.product.id == product.id);

  double get subTotal => _items.fold(
        0,
        (total, item) => total + (item.product.price ?? 0) * item.quantity,
      );

  double get total => subTotal + _calculateShipping();
  int get totalItems => _items.fold(0, (sum, item) => sum + item.quantity);

  int _calculateShipping() => 0;

  Future<void> clearCart() async {
    final token = _authToken;
    if (token == null || token.isEmpty) {
      clearLocalCart();
      return;
    }
    final version = ++_sessionVersion;
    try {
      await CartService.clearCart(authToken: token);
      if (version == _sessionVersion && token == _authToken) {
        _items.clear();
        _errorMessage = null;
        notifyListeners();
      }
      return;
    } on CartApiException catch (error) {
      _authenticationExpired = error.statusCode == 401 || error.statusCode == 403;
      _errorMessage = _authenticationExpired
          ? 'Your session has expired. Please log in again.'
          : error.message;
      notifyListeners();
      return;
    } catch (_) {
      _errorMessage = 'Unable to clear your cart. Please try again.';
      notifyListeners();
      return;
    }
  }

  void clearLocalCart() {
    _sessionVersion++;
    _pendingProductIds.clear();
    _items.clear();
    _errorMessage = null;
    _authenticationExpired = false;
    _isLoading = false;
    notifyListeners();
  }

  String? _requireProductId(Product product) {
    final id = product.id?.trim();
    if (id == null || id.isEmpty) {
      _errorMessage = 'This product cannot be added to the cart.';
      notifyListeners();
      return null;
    }
    return id;
  }

  bool _beginMutation(String productId) {
    if (_authToken == null || _authToken!.isEmpty) return true;
    if (_pendingProductIds.contains(productId)) return false;
    _pendingProductIds.add(productId);
    _errorMessage = null;
    return true;
  }

  Future<void> _syncMutation(
    String productId,
    List<CartItem> before,
    Future<Map<String, dynamic>> Function() request,
  ) async {
    final version = _sessionVersion;
    if (_authToken == null || _authToken!.isEmpty) return;
    try {
      final response = await request();
      if (version == _sessionVersion) _replaceFromBackend(response);
    } on CartApiException catch (error) {
      if (version == _sessionVersion) {
        _authenticationExpired = error.statusCode == 401 || error.statusCode == 403;
        if (_authenticationExpired) {
          _items.clear();
        } else {
          _restore(before);
        }
        _errorMessage = _authenticationExpired
            ? 'Your session has expired. Please log in again.'
            : error.message;
        notifyListeners();
      }
    } catch (_) {
      if (version == _sessionVersion) {
        _restore(before);
        _errorMessage = 'Unable to update your cart. Check your connection and try again.';
        notifyListeners();
      }
    } finally {
      _pendingProductIds.remove(productId);
    }
  }

  void _replaceFromBackend(Map<String, dynamic> response) {
    final rawItems = response['items'];
    final mapped = rawItems is List
        ? rawItems.whereType<Map>().map(_itemFromJson).whereType<CartItem>().toList()
        : <CartItem>[];
    _items
      ..clear()
      ..addAll(mapped);
    _errorMessage = null;
    _authenticationExpired = false;
    notifyListeners();
  }

  static CartItem? _itemFromJson(Map raw) {
    final item = Map<String, dynamic>.from(raw);
    final productData = item['product'] is Map
        ? Map<String, dynamic>.from(item['product'] as Map)
        : <String, dynamic>{};
    final productId = (productData['_id'] ?? productData['id'] ?? item['product'])?.toString();
    if (productId == null || productId.isEmpty) return null;
    final image = item['image']?.toString() ?? _firstImage(productData);
    final price = _number(item['price'] ?? productData['price']) ?? 0;
    final quantity = (_number(item['quantity']) ?? 1).toInt();
    if (quantity <= 0) return null;
    return CartItem(
      product: Product(
        id: productId,
        name: item['name']?.toString() ??
            productData['title']?.toString() ??
            productData['name']?.toString() ??
            'Unnamed product',
        price: price,
        images: image == null ? const [] : [image],
        category: productData['category']?.toString(),
      ),
      quantity: quantity,
    );
  }

  static String? _firstImage(Map<String, dynamic> product) {
    final images = product['images'];
    if (images is List && images.isNotEmpty) return images.first?.toString();
    return null;
  }

  static double? _number(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  List<CartItem> _copyItems() => _items
      .map((item) => CartItem(product: item.product, quantity: item.quantity))
      .toList();

  void _restore(List<CartItem> snapshot) {
    _items
      ..clear()
      ..addAll(snapshot);
  }

  int getProductQuantity(Product product) =>
      getCartItem(product)?.quantity ?? 0;
}
