import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hotel_pos/services/counter_inventory_refresh_policy.dart';

void main() {
  group('isOfflineInventoryRefreshTransportFailure', () {
    test('allows cached-stock fallback for socket failures', () {
      expect(
        isOfflineInventoryRefreshTransportFailure(
          SocketException('connection refused'),
        ),
        isTrue,
      );
    });

    test('allows cached-stock fallback for timed-out requests', () {
      expect(
        isOfflineInventoryRefreshTransportFailure(
          TimeoutException('request timed out'),
        ),
        isTrue,
      );
    });

    test('allows cached-stock fallback for HTTP client transport failures', () {
      expect(
        isOfflineInventoryRefreshTransportFailure(
          http.ClientException('connection closed'),
        ),
        isTrue,
      );
    });

    test('fails closed for backend, parsing and unexpected errors', () {
      expect(
        isOfflineInventoryRefreshTransportFailure(
          Exception('backend returned 403 Forbidden'),
        ),
        isFalse,
      );
      expect(
        isOfflineInventoryRefreshTransportFailure(
          FormatException('invalid stock response'),
        ),
        isFalse,
      );
      expect(
        isOfflineInventoryRefreshTransportFailure(
          StateError('unexpected stock state'),
        ),
        isFalse,
      );
    });
  });
}
