import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hotel_pos/services/counter_inventory_refresh_policy.dart';

void main() {
  group('isOfflineTransportFailure', () {
    test('allows cached-stock fallback for socket failures', () {
      expect(
        isOfflineTransportFailure(
          SocketException('connection refused'),
        ),
        isTrue,
      );
    });

    test('allows cached-stock fallback for timed-out requests', () {
      expect(
        isOfflineTransportFailure(
          TimeoutException('request timed out'),
        ),
        isTrue,
      );
    });

    test('allows cached-stock fallback for HTTP client transport failures', () {
      expect(
        isOfflineTransportFailure(
          http.ClientException('connection closed'),
        ),
        isTrue,
      );
    });

    test('fails closed for backend, parsing and unexpected errors', () {
      expect(
        isOfflineTransportFailure(
          Exception('backend returned 403 Forbidden'),
        ),
        isFalse,
      );
      expect(
        isOfflineTransportFailure(
          FormatException('invalid stock response'),
        ),
        isFalse,
      );
      expect(
        isOfflineTransportFailure(
          StateError('unexpected stock state'),
        ),
        isFalse,
      );
    });
  });

  group('hasCounterInventoryUpdateConfirmation', () {
    test('requires a returned row with an id', () {
      expect(hasCounterInventoryUpdateConfirmation([]), isFalse);
      expect(hasCounterInventoryUpdateConfirmation(null), isFalse);
      expect(
        hasCounterInventoryUpdateConfirmation([{'name': 'Tea'}]),
        isFalse,
      );
      expect(
        hasCounterInventoryUpdateConfirmation([{'id': 42}]),
        isTrue,
      );
    });
  });
}
