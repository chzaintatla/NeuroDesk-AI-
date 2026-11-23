import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:neurodesk/core/network/api_client.dart';

/// The one plan sold: Pro, monthly. The price shown comes from the server's plan; this is only the fallback.
const kMonthlyPriceLabel = r'$10.00 / month';
const kProPlanSlug = 'pro';

/// Where to send the money. The server's saved bank details win; these are used when the server cannot be reached.
const kFallbackBank = {
  'bank_name': 'NayaPay',
  'account_number': '03245914002',
  'account_title': 'Muhammad Zain Ul Abidin',
};

const kActivationPolicy = 'Your subscription is activated within 24 to 48 hours after we verify your payment.';

/// Whether this account has a paid (or granted) plan. The server decides; the answer is cached so the app can open
/// offline, and a premium user never sees a paywall or a Pro card.
class PremiumController extends Notifier<bool> {
  static const _key = 'is_premium';

  @override
  bool build() {
    SharedPreferences.getInstance().then((p) {
      if (p.getBool(_key) == true) state = true;
    });
    return false;
  }

  /// Asks the server. A network failure keeps the last known answer; a signed-out user is never premium.
  Future<bool> refresh() async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getString('access_token') ?? '').isEmpty) {
      await prefs.setBool(_key, false);
      return state = false;
    }
    try {
      final r = await apiClient.get('/portal/me');
      final ok = (r.data is Map) && ((r.data['entitlements'] ?? const {})['subscribed'] == true);
      await prefs.setBool(_key, ok);
      return state = ok;
    } on DioException {
      return prefs.getBool(_key) ?? false;
    } catch (_) {
      return prefs.getBool(_key) ?? false;
    }
  }

  Future<void> clear() async {
    (await SharedPreferences.getInstance()).setBool(_key, false);
    state = false;
  }
}

final premiumProvider = NotifierProvider<PremiumController, bool>(PremiumController.new);

class PaymentInfo {
  PaymentInfo({required this.bank, required this.title, required this.number, required this.planId, required this.priceLabel, this.features = const []});
  final String bank, title, number, priceLabel;
  final int? planId;
  final List<String> features; // the plan's feature list, edited by an admin in the web portal
}

/// Bank details and the Pro plan's id and price from the server, with the built-in values as a fallback.
Future<PaymentInfo> loadPaymentInfo() async {
  var bank = kFallbackBank['bank_name']!, title = kFallbackBank['account_title']!, number = kFallbackBank['account_number']!;
  int? planId;
  var price = kMonthlyPriceLabel;
  var features = <String>[];
  try {
    final info = (await apiClient.get('/portal/payment-info')).data;
    if (info is Map) {
      if ('${info['bank_name'] ?? ''}'.isNotEmpty) bank = '${info['bank_name']}';
      if ('${info['account_title'] ?? ''}'.isNotEmpty) title = '${info['account_title']}';
      if ('${info['account_number'] ?? ''}'.isNotEmpty) number = '${info['account_number']}';
    }
  } catch (_) {}
  try {
    final plans = (await apiClient.get('/portal/plans')).data;
    if (plans is List) {
      final p = plans.cast<Map>().firstWhere((p) => p['slug'] == kProPlanSlug, orElse: () => const {});
      if (p.isNotEmpty) {
        planId = p['id'] as int?;
        if (p['features'] is List) features = (p['features'] as List).map((e) => '$e').where((e) => e.isNotEmpty).toList();
        final cents = p['price_monthly_cents'];
        if (cents is int) price = '\$${(cents / 100).toStringAsFixed(2)} / month';
      }
    }
  } catch (_) {}
  return PaymentInfo(bank: bank, title: title, number: number, planId: planId, priceLabel: price, features: features);
}

/// Sends the receipt picture. Throws a readable message on failure.
Future<void> submitReceipt({required int planId, required String receiptPath, String reference = ''}) async {
  try {
    await apiClient.postForm('/portal/subscription/payments', {'plan_id': planId, 'billing_cycle': 'monthly', 'transaction_ref': reference}, filePath: receiptPath, fileField: 'receipt');
  } on DioException catch (e) {
    final d = e.response?.data;
    throw Exception(d is Map && d['detail'] != null ? '${d['detail']}' : 'Could not send the receipt. Check your connection and try again.');
  }
}
