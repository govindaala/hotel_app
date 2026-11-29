import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// True only for transport failures where the app may use its local stock cache.
///
/// Backend responses (including authorization, PostgREST and server errors),
/// malformed payloads and programming errors must fail closed: they are not
/// evidence that the device is offline.
bool isOfflineInventoryRefreshTransportFailure(Object error) {
  return error is SocketException ||
      error is TimeoutException ||
      error is http.ClientException;
}
