import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// True only for transport failures where an offline retry may be queued.
///
/// Backend responses (including authorization, PostgREST and server errors),
/// malformed payloads and programming errors must fail closed: they are not
/// evidence that the device is offline.
bool isOfflineTransportFailure(Object error) {
  return error is SocketException ||
      error is TimeoutException ||
      error is http.ClientException;
}

/// True only when the backend confirms at least one matching inventory row
/// was updated. PostgREST can return an empty list when RLS or a stale ID
/// filters every row, without throwing an exception.
bool hasCounterInventoryUpdateConfirmation(Object? response) {
  if (response is! List) return false;
  return response.any((row) => row is Map && row['id'] != null);
}
