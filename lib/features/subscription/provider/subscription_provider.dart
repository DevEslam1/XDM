import 'package:material_ui/material_ui.dart';

import '../../../core/domain/subscription/subscription_plan.dart';
import '../../../core/domain/subscription/subscription_status.dart';
import '../../../core/domain/subscription/subscription_tier.dart';
import '../../../core/services/subscription/purchase_service.dart';
import '../../../core/services/subscription/subscription_service.dart';

/// Explicit purchase lifecycle states surfaced to subscription UI.
enum PurchaseLifecycleState {
  idle,
  pending,
  verifying,
  active,
  failed,
}

/// Optional receipt verification hook for testing or custom verification flows.
typedef ReceiptVerifier = Future<bool> Function(String receipt);

/// ViewModel for the subscription screen.
class SubscriptionProvider extends ChangeNotifier {
  SubscriptionProvider({
    required SubscriptionService subscriptionService,
    required PurchaseService purchaseService,
    ReceiptVerifier? receiptVerifier,
  })  : _subscriptionService = subscriptionService,
        _purchaseService = purchaseService,
        _receiptVerifier = receiptVerifier {
    _subscriptionService.addListener(_onSubscriptionChanged);
    if (_subscriptionService.isPremium) {
      _purchaseState = PurchaseLifecycleState.active;
    }
  }

  final SubscriptionService _subscriptionService;
  final PurchaseService _purchaseService;
  final ReceiptVerifier? _receiptVerifier;

  SubscriptionPlan? _selectedPlan;
  PurchaseLifecycleState _purchaseState = PurchaseLifecycleState.idle;
  bool _isPurchasing = false;
  bool _isRestoring = false;
  String? _error;
  String? _restoreEmptyMessage;
  bool _disposed = false;

  // ── Delegated getters ──
  SubscriptionStatus get status => _subscriptionService.status;
  SubscriptionTier get tier => _subscriptionService.tier;
  bool get isPremium => _subscriptionService.isPremium;
  bool get isFree => _subscriptionService.isFree;
  bool get isValidating => _subscriptionService.isValidating;
  bool get inGracePeriod => _subscriptionService.inGracePeriod;
  DateTime? get expiresAt => _subscriptionService.expiresAt;
  String? get planId => _subscriptionService.planId;
  List<SubscriptionPlan> get availablePlans =>
      _subscriptionService.availablePlans;
  PurchaseLifecycleState get purchaseState => _purchaseState;
  bool get isPurchasing => _isPurchasing;
  bool get isRestoring => _isRestoring;
  String? get error => _error;
  String? get restoreEmptyMessage => _restoreEmptyMessage;
  SubscriptionPlan? get selectedPlan => _selectedPlan;

  bool get isAnnualBestValue => true;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  // ── Actions ──

  void selectPlan(SubscriptionPlan plan) {
    _selectedPlan = plan;
    if (_purchaseState == PurchaseLifecycleState.failed) {
      _purchaseState = PurchaseLifecycleState.idle;
    }
    _error = null;
    _safeNotify();
  }

  Future<bool> purchaseSelectedPlan() async {
    final plan = _selectedPlan;
    if (plan == null) {
      _purchaseState = PurchaseLifecycleState.failed;
      _error = 'No plan selected';
      _safeNotify();
      return false;
    }

    _isPurchasing = true;
    _purchaseState = PurchaseLifecycleState.pending;
    _error = null;
    _restoreEmptyMessage = null;
    _safeNotify();

    try {
      final result = await _purchaseService.purchase(plan);
      if (result.success) {
        _purchaseState = PurchaseLifecycleState.verifying;
        _safeNotify();

        final verifier = _receiptVerifier;
        if (verifier != null) {
          final verified = await verifier(result.receipt ?? '');
          if (!verified) {
            _purchaseState = PurchaseLifecycleState.failed;
            _error = 'Receipt verification failed. Please retry.';
            _safeNotify();
            return false;
          }
        }

        _purchaseState = PurchaseLifecycleState.active;
        _error = null;
        _safeNotify();
        return true;
      } else {
        _purchaseState = PurchaseLifecycleState.failed;
        _error = result.error ?? 'Purchase failed';
        _safeNotify();
        return false;
      }
    } catch (e) {
      _purchaseState = PurchaseLifecycleState.failed;
      _error = e.toString();
      _safeNotify();
      return false;
    } finally {
      _isPurchasing = false;
      _safeNotify();
    }
  }

  Future<bool> restorePurchases() async {
    _isRestoring = true;
    _error = null;
    _restoreEmptyMessage = null;
    _safeNotify();

    try {
      final success = await _purchaseService.restorePurchases();
      if (success) {
        _purchaseState = PurchaseLifecycleState.active;
      } else {
        _error = 'No purchases to restore';
        _restoreEmptyMessage =
            'No active purchases were found for this account.';
      }
      _safeNotify();
      return success;
    } catch (e) {
      _error = e.toString();
      _restoreEmptyMessage = 'No active purchases were found for this account.';
      _safeNotify();
      return false;
    } finally {
      _isRestoring = false;
      _safeNotify();
    }
  }

  void clearError() {
    _error = null;
    if (_purchaseState == PurchaseLifecycleState.failed) {
      _purchaseState = PurchaseLifecycleState.idle;
    }
    _safeNotify();
  }

  void _onSubscriptionChanged() {
    if (_subscriptionService.isPremium &&
        _purchaseState != PurchaseLifecycleState.active) {
      _purchaseState = PurchaseLifecycleState.active;
    }
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _subscriptionService.removeListener(_onSubscriptionChanged);
    super.dispose();
  }
}
