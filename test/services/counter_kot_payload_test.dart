import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hotel_pos/services/counter_kot_payload.dart';

void main() {
  group('buildCounterKotPayload', () {
    const kotId = 'f36e2b2c-8f2a-4cc2-8a23-f3b9db89c7ab';
    const createdAt = '2026-12-01T09:00:00.000Z';
    final items = <Map<String, dynamic>>[
      {
        'name': 'Masala Tea',
        'item_name': 'Masala Tea (Regular)',
        'qty': 2,
        'price': 20,
        'total': 40,
      },
    ];

    test('keeps the same identity and order data for an offline retry', () {
      final online = buildCounterKotPayload(
        id: kotId,
        storeCode: 'STORE-1',
        tableNo: 4,
        tableName: 'Table 4',
        items: items,
        customerName: 'Guest',
        customerPhone: '9000000000',
        createdAt: createdAt,
        source: 'COUNTER_POS',
      );
      final offline = buildCounterKotPayload(
        id: kotId,
        storeCode: 'STORE-1',
        tableNo: 4,
        tableName: 'Table 4',
        items: items,
        customerName: 'Guest',
        customerPhone: '9000000000',
        createdAt: createdAt,
        source: 'COUNTER_POS_OFFLINE',
      );

      expect(online['id'], kotId);
      expect(offline['id'], online['id']);
      expect(offline['created_at'], online['created_at']);
      expect(offline['store_code'], online['store_code']);
      expect(jsonDecode(offline['items'] as String),
          jsonDecode(online['items'] as String));
      expect(online['source'], 'COUNTER_POS');
      expect(offline['source'], 'COUNTER_POS_OFFLINE');
    });

    test('rejects an empty KOT identity before creating a queue payload', () {
      expect(
        () => buildCounterKotPayload(
          id: '  ',
          storeCode: 'STORE-1',
          tableNo: 4,
          tableName: 'Table 4',
          items: items,
          customerName: 'Guest',
          customerPhone: '',
          createdAt: createdAt,
          source: 'COUNTER_POS_OFFLINE',
        ),
        throwsArgumentError,
      );
    });

    test('rejects an empty store identity before creating a queue payload', () {
      expect(
        () => buildCounterKotPayload(
          id: kotId,
          storeCode: '  ',
          tableNo: 4,
          tableName: 'Table 4',
          items: items,
          customerName: 'Guest',
          customerPhone: '',
          createdAt: createdAt,
          source: 'COUNTER_POS_OFFLINE',
        ),
        throwsArgumentError,
      );
    });
  });
}
