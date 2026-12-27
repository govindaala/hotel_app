import 'package:flutter_test/flutter_test.dart';
import 'package:hotel_pos/services/staff_pin_vault.dart';

void main() {
  group('StaffPinVault key isolation', () {
    test('staff PIN keys are scoped to both store and staff ID', () {
      expect(
        StaffPinVault.staffKey('STORE-1', 'WAITER-1'),
        isNot(StaffPinVault.staffKey('STORE-2', 'WAITER-1')),
      );
      expect(
        StaffPinVault.staffKey('STORE-1', 'WAITER-1'),
        isNot(StaffPinVault.staffKey('STORE-1', 'WAITER-2')),
      );
    });

    test('master PIN keys are scoped to the store', () {
      expect(
        StaffPinVault.masterKey('STORE-1'),
        isNot(StaffPinVault.masterKey('STORE-2')),
      );
    });
  });

  group('StaffPinVault persisted cache sanitization', () {
    test('removes PINs while retaining non-sensitive staff fields', () {
      final sanitized = StaffPinVault.sanitizeStaffRows([
        {
          'store_code': 'STORE-1',
          'staff_id': 'W1',
          'name': 'Waiter One',
          'role': 'waiter',
          'pin': '1234',
          'is_active': true,
        },
      ]);

      expect(sanitized, [
        {
          'store_code': 'STORE-1',
          'staff_id': 'W1',
          'name': 'Waiter One',
          'role': 'waiter',
          'is_active': true,
        },
      ]);
      expect(sanitized.first.containsKey('pin'), isFalse);
    });

    test('does not mutate the in-memory staff record', () {
      final original = {
        'store_code': 'STORE-1',
        'staff_id': 'W1',
        'pin': '1234',
      };

      StaffPinVault.sanitizeStaffRows([original]);

      expect(original['pin'], '1234');
    });
  });
}
