// FU56: the licence refusal's tenantHasAdmin, a boolean only. An older
// platform sends none, and the app reads that as null (keeps Ask my admin).
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/api/models/licence_refusal.dart';

void main() {
  const base = <String, Object?>{
    'error': 'licence_basic',
    'message': 'This app needs an Advanced licence',
    'extension': '204',
    'extensionName': 'Warehouse',
    'refusalToken': 'refusal-1',
  };

  test('absent (an older platform) reads as null', () {
    final r = LicenceRefusal.fromJson(base);
    expect(r.tenantHasAdmin, isNull);
    expect(r.toJson().containsKey('tenantHasAdmin'), isFalse);
  });

  test('true and false read as sent', () {
    expect(
      LicenceRefusal.fromJson({...base, 'tenantHasAdmin': true}).tenantHasAdmin,
      isTrue,
    );
    expect(
      LicenceRefusal.fromJson({
        ...base,
        'tenantHasAdmin': false,
      }).tenantHasAdmin,
      isFalse,
    );
  });
}
