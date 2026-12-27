import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores staff and master PINs using Android's encrypted secure storage.
///
/// The in-memory staff rows may contain a PIN while the LAN server is running,
/// but persisted SharedPreferences caches never contain PIN values.
class StaffPinVault {
  StaffPinVault._();

  static final StaffPinVault instance = StaffPinVault._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
  );

  static const String _staffCachePrefix = 'saved_staff_cache_';
  static const String _legacyStaffPrefix = 'cached_staff_pin_';
  static const String _legacyMasterPrefix = 'cached_master_pin_';

  static String staffKey(String storeCode, String staffId) =>
      'staff_pin_${Uri.encodeComponent(storeCode.trim())}_'
      '${Uri.encodeComponent(staffId.trim())}';

  static String masterKey(String storeCode) =>
      'master_pin_${Uri.encodeComponent(storeCode.trim())}';

  Future<void> writeStaffPin(String storeCode, String staffId, String pin) async {
    if (storeCode.trim().isEmpty || staffId.trim().isEmpty || pin.isEmpty) {
      throw ArgumentError('Store code, staff ID and PIN are required.');
    }
    await _storage.write(key: staffKey(storeCode, staffId), value: pin);
  }

  Future<String?> readStaffPin(String storeCode, String staffId) =>
      _storage.read(key: staffKey(storeCode, staffId));

  Future<void> deleteStaffPin(String storeCode, String staffId) =>
      _storage.delete(key: staffKey(storeCode, staffId));

  Future<void> writeMasterPin(String storeCode, String pin) async {
    if (storeCode.trim().isEmpty || pin.isEmpty) {
      throw ArgumentError('Store code and master PIN are required.');
    }
    await _storage.write(key: masterKey(storeCode), value: pin);
  }

  Future<String?> readMasterPin(String storeCode) =>
      _storage.read(key: masterKey(storeCode));

  static List<Map<String, dynamic>> sanitizeStaffRows(
    Iterable<Map<String, dynamic>> rows,
  ) {
    return rows.map((row) {
      final safeRow = Map<String, dynamic>.from(row);
      safeRow.remove('pin');
      return safeRow;
    }).toList();
  }

  Future<List<Map<String, dynamic>>> hydrateStaffPins(
    Iterable<Map<String, dynamic>> rows, {
    required String fallbackStoreCode,
  }) async {
    final hydrated = <Map<String, dynamic>>[];
    for (final source in rows) {
      final row = Map<String, dynamic>.from(source);
      final storeCode = (row['store_code']?.toString().trim().isNotEmpty ?? false)
          ? row['store_code'].toString().trim()
          : fallbackStoreCode;
      final staffId = row['staff_id']?.toString().trim() ?? '';
      final suppliedPin = row.remove('pin')?.toString() ?? '';

      if (staffId.isNotEmpty && suppliedPin.isNotEmpty) {
        await writeStaffPin(storeCode, staffId, suppliedPin);
      }

      if (staffId.isNotEmpty) {
        final securePin = await readStaffPin(storeCode, staffId);
        if (securePin != null && securePin.isNotEmpty) {
          row['pin'] = securePin;
        }
      }
      hydrated.add(row);
    }
    return hydrated;
  }

  Future<void> persistStaffCache(
    SharedPreferences preferences,
    String storeCode,
    Iterable<Map<String, dynamic>> rows,
  ) async {
    await preferences.setString(
      '$_staffCachePrefix$storeCode',
      jsonEncode(sanitizeStaffRows(rows)),
    );
  }

  /// Moves legacy PINs out of plaintext preferences before the app restores a
  /// cached session. A legacy key is removed only after secure storage succeeds.
  Future<void> migrateLegacyPreferences(SharedPreferences preferences) async {
    final cacheKeys = preferences
        .getKeys()
        .where((key) => key.startsWith(_staffCachePrefix))
        .toList();

    for (final cacheKey in cacheKeys) {
      final raw = preferences.getString(cacheKey);
      if (raw == null) continue;
      final decoded = jsonDecode(raw);
      if (decoded is! List) continue;

      final fallbackStoreCode = cacheKey.substring(_staffCachePrefix.length);
      final safeRows = <Map<String, dynamic>>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final row = Map<String, dynamic>.from(item);
        final storeCode = (row['store_code']?.toString().trim().isNotEmpty ?? false)
            ? row['store_code'].toString().trim()
            : fallbackStoreCode;
        final staffId = row['staff_id']?.toString().trim() ?? '';
        final embeddedPin = row.remove('pin')?.toString() ?? '';
        final legacyKey = '$_legacyStaffPrefix${storeCode}_${staffId}';
        final legacyPin = preferences.getString(legacyKey);
        final pin = embeddedPin.isNotEmpty ? embeddedPin : (legacyPin ?? '');

        if (staffId.isNotEmpty && pin.isNotEmpty) {
          await writeStaffPin(storeCode, staffId, pin);
        }
        if (legacyPin != null && legacyPin.isNotEmpty) {
          await preferences.remove(legacyKey);
        }
        safeRows.add(row);
      }
      await preferences.setString(cacheKey, jsonEncode(safeRows));
    }

    final knownStoreCodes = <String>{
      ...cacheKeys.map((key) => key.substring(_staffCachePrefix.length)),
      preferences.getString('saved_store_code') ?? '',
    }..removeWhere((code) => code.isEmpty);
    final storeCodesByLength = knownStoreCodes.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final remainingLegacyStaffKeys = preferences
        .getKeys()
        .where((key) => key.startsWith(_legacyStaffPrefix))
        .toList();
    for (final legacyKey in remainingLegacyStaffKeys) {
      for (final storeCode in storeCodesByLength) {
        final keyPrefix = '$_legacyStaffPrefix${storeCode}_';
        if (!legacyKey.startsWith(keyPrefix)) continue;
        final staffId = legacyKey.substring(keyPrefix.length);
        final legacyPin = preferences.getString(legacyKey);
        if (staffId.isNotEmpty && legacyPin != null && legacyPin.isNotEmpty) {
          await writeStaffPin(storeCode, staffId, legacyPin);
          await preferences.remove(legacyKey);
        }
        break;
      }
    }

    final savedStoreCode = preferences.getString('saved_store_code') ?? '';
    final savedStaffId = preferences.getString('saved_staff_id') ?? '';
    if (savedStoreCode.isNotEmpty && savedStaffId.isNotEmpty) {
      final legacyKey = '$_legacyStaffPrefix${savedStoreCode}_${savedStaffId}';
      final legacyPin = preferences.getString(legacyKey);
      if (legacyPin != null && legacyPin.isNotEmpty) {
        final currentPin = await readStaffPin(savedStoreCode, savedStaffId);
        if (currentPin == null || currentPin.isEmpty) {
          await writeStaffPin(savedStoreCode, savedStaffId, legacyPin);
        }
        await preferences.remove(legacyKey);
      }
    }

    final masterKeys = preferences
        .getKeys()
        .where((key) => key.startsWith(_legacyMasterPrefix))
        .toList();
    for (final legacyKey in masterKeys) {
      final storeCode = legacyKey.substring(_legacyMasterPrefix.length);
      final legacyPin = preferences.getString(legacyKey);
      if (storeCode.isNotEmpty && legacyPin != null && legacyPin.isNotEmpty) {
        await writeMasterPin(storeCode, legacyPin);
        await preferences.remove(legacyKey);
      }
    }
  }
}
