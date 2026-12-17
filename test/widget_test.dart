import 'package:flutter_test/flutter_test.dart';
import 'package:phone_pad/pad_state.dart';

void main() {
  test('face button bits stay distinct', () {
    expect(PadButtons.a | PadButtons.b | PadButtons.x | PadButtons.y, 15);
  });
}
