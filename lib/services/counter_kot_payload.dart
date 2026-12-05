import 'dart:convert';

/// Builds a KOT payload with a caller-generated stable ID.
///
/// Generate [id] before the online insert and reuse it for the offline retry.
/// This lets the sync path recognize an ambiguous commit by the same key.
Map<String, dynamic> buildCounterKotPayload({
  required String id,
  required String storeCode,
  required int tableNo,
  required String tableName,
  required List<Map<String, dynamic>> items,
  required String customerName,
  required String customerPhone,
  required String createdAt,
  required String source,
}) {
  if (id.trim().isEmpty) {
    throw ArgumentError.value(id, 'id', 'KOT identity must not be empty');
  }
  if (storeCode.trim().isEmpty) {
    throw ArgumentError.value(
      storeCode,
      'storeCode',
      'Store identity must not be empty',
    );
  }

  return {
    'id': id,
    'store_code': storeCode,
    'restaurant_id': storeCode,
    'table_no': tableNo,
    'table_name': tableName,
    'items': jsonEncode(items),
    'status': 'pending',
    'source': source,
    'waiter_id': 'COUNTER',
    'customer_name': customerName,
    'customer_phone': customerPhone,
    'created_at': createdAt,
  };
}
