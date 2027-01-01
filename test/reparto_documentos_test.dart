import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pilotlingo_ia/reparto_documentos.dart';

void main() {
  test('documentos largos: reparto acordado por cantidad', () {
    int cada(int n) => repartirEspacio(List.filled(n, 50000)).first;
    expect(cada(1), 8000);
    expect(cada(2), closeTo(7500, 100));
    expect(cada(3), closeTo(5000, 100));
    expect(cada(5), closeTo(3000, 100));
    expect(repartirEspacio([]), isEmpty);
  });

  test('lo que sobra de los cortos pasa a los largos, en su orden', () {
    final e = repartirEspacio([50000, 500, 4000]);
    expect(e[0], 8000);
    expect(e[1], greaterThanOrEqualTo(500));
    expect(e[2], greaterThanOrEqualTo(4000));
  });

  test('nunca se pasa del máximo del servidor', () {
    final azar = Random(7);
    for (var v = 0; v < 2000; v++) {
      final largos = List.generate(
        1 + azar.nextInt(5),
        (_) => 1 + azar.nextInt(20000),
      );
      final e = repartirEspacio(largos);
      final texto = [
        for (var i = 0; i < largos.length; i++)
          '${encabezadoDocumento('n' * 90)}${'x' * min(largos[i], e[i])}',
      ].join('\n\n');
      expect(texto.length, lessThanOrEqualTo(kMaxCaracteresPago));
    }
  });

  test('el resumen se reutiliza o se rehace según el espacio', () {
    expect(resumenSirve(null, 0, 3000), isFalse);
    expect(resumenSirve('x' * 2800, 3000, 3000), isTrue);
    expect(resumenSirve('x' * 2800, 2980, 3000), isTrue);
    expect(resumenSirve('x' * 7000, 8000, 3000), isFalse);
    expect(resumenSirve('x' * 2800, 3000, 8000), isFalse);
  });
}
