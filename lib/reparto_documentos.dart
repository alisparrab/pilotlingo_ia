// Reparto del texto de los documentos en los planes de pago.
//
// En cada consulta se envían como máximo 15.000 caracteres entre todos los
// documentos activos: con 1, hasta 8.000; con 2, 7.500 cada uno; con 3,
// 5.000; con 5, 3.000. Lo que no usa un documento corto pasa a los largos.

import 'dart:math';

/// Máximo entre todos los documentos. Es también el tope del servidor.
const int kMaxCaracteresPago = 15000;

/// Máximo de un solo documento.
const int kMaxCaracteresPorDocumento = 8000;

/// Máximo de texto que se envía a resumir (unas 100 páginas).
const int kMaxCaracteresAResumir = 200000;

// Espacio para el nombre del documento y los separadores.
const int _margenEncabezado = 60;

/// Título que identifica a cada documento dentro de la consulta.
String encabezadoDocumento(String nombre) {
  final corto = nombre.length > 50 ? nombre.substring(0, 50) : nombre;
  return '[$corto]\n';
}

/// Caracteres disponibles para cada documento, en el mismo orden.
List<int> repartirEspacio(List<int> largos) {
  final espacios = List.filled(largos.length, 0);
  // De menor a mayor: así lo que sobra de los cortos queda para los largos.
  final orden = List.generate(largos.length, (i) => i)
    ..sort((a, b) => largos[a].compareTo(largos[b]));

  var libre = kMaxCaracteresPago - _margenEncabezado * largos.length;
  var faltan = largos.length;
  for (final i in orden) {
    final parte = min(libre ~/ faltan, kMaxCaracteresPorDocumento);
    espacios[i] = parte;
    libre -= min(parte, largos[i]);
    faltan--;
  }
  return espacios;
}

/// true si un resumen ya guardado sirve para el espacio actual: cabe y no se
/// pidió para un espacio mucho menor (perdería detalle sin necesidad).
bool resumenSirve(String? resumen, int limite, int espacio) =>
    resumen != null &&
    resumen.isNotEmpty &&
    resumen.length <= espacio &&
    limite >= espacio * 0.85;
