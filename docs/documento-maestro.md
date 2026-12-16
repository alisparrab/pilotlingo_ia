# Documento Maestro — Pilot Lingo IA

*Estado del proyecto, arquitectura, decisiones técnicas y plan de validación*

Versión de trabajo: 11 de diciembre de 2026

## 1. Propósito y reglas de continuidad

Este documento consolida el contexto conocido de Pilot Lingo IA para continuar su desarrollo en un Proyecto de ChatGPT sin perder decisiones previas. Es una fotografía de trabajo basada en la información disponible; debe actualizarse cuando se revisen los archivos y se ejecuten nuevas pruebas.

- Conservar el proyecto Supabase existente. No crear otro backend ni reconstruir el que ya existe.
- No renombrar el proyecto Supabase ni crear tablas internas alternativas sin una necesidad técnica demostrada.
- Entregar archivos completos y listos para reemplazar, especialmente main.dart y las Edge Functions.
- Antes de modificar, revisar el archivo completo y la estructura real del backend.
- Distinguir siempre entre funcionalidades implementadas, funcionalidades probadas y tareas pendientes.
- No declarar terminado un módulo solo porque exista código para él.

## 2. Identificación del proyecto

| Campo | Valor |
|---|---|
| Nombre visible | Pilot Lingo IA |
| Identificador técnico / carpeta | pilotlingo_ia               |
| Ruta local conocida             | C:\src\pilotlingo_ia        |
| Plataforma inicial              | Android                     |
| Tecnología                      | Flutter / Dart              |
| Herramientas locales            | Android Studio y VS Code    |
| Backend                         | Proyecto Supabase existente |
| Edge Function principal         | procesar-audio              |

## 3. Arquitectura y backend Supabase existente

La aplicación utiliza un backend Supabase ya creado y probado en etapas anteriores. Los siguientes elementos se han identificado en el historial del proyecto; antes de cualquier cambio se debe contrastar su estado actual directamente en Supabase.

### 3.1 Autenticación

- Autenticación por correo electrónico habilitada.
- Se desea incorporar inicio de sesión con Google.
- La aplicación debe asociar los datos del usuario autenticado mediante su identificador de Auth (usuario_id).

### 3.2 Tablas conocidas

| Tabla              | Campos conocidos                                                                                               | Uso                                              |
|--------------------|----------------------------------------------------------------------------------------------------------------|--------------------------------------------------|
| usuarios_planes    | plan_actual; sesiones_free_restantes; minutos_bolsa_totales; minutos_consumidos; fecha_vencimiento; usuario_id | Plan, sesiones y saldo/consumo del usuario.      |
| documentos_usuario | nombre_archivo; texto_extraido; usuario_id                                                                     | Documentos y texto extraído asociado al usuario. |

Observación importante: en una revisión anterior se informó que estas tablas no mostraban RLS habilitado. Este punto debe verificarse en el estado actual y resolverse de forma segura antes de producción; no asumir que la seguridad está configurada.

### 3.3 Edge Function procesar-audio

La función existente recibe, según el contrato conocido, los siguientes datos:

- usuario_id
- audio_base64 y mime_type
- segundos_audio
- contexto y notas_usuario
- documentos_ids
- texto_prueba

La función procesa audio, consulta la información de usuario/plan y utiliza Gemini. Se ha trabajado con Gemini como modelo principal y un modelo alternativo como respaldo. En el historial aparecen referencias a Gemini 3.8 como principal y 3.1 como respaldo, así como manejo de errores 429, 500, 502, 503 y 504. Confirmar los nombres/identificadores exactos configurados antes de modificar.

## 4. Aplicación Flutter: módulos y comportamiento esperado

| Módulo                  | Comportamiento esperado                                                                  |
|-------------------------|------------------------------------------------------------------------------------------|
| Login y registro        | Acceso mediante Supabase Auth; las pantallas privadas deben requerir sesión autenticada. |
| Configurar Sesión       | Elegir contexto de conversación y preparar la sesión.                                    |
| Copiloto en Vivo        | Capturar audio, detectar pausas/turnos y presentar estrategia y respuesta.               |
| Transcripción de Sesión | Mostrar el contenido transcrito y los resultados de la sesión.                           |
| Perfil e Historial      | Consultar perfil, plan, saldo y sesiones anteriores.                                     |
| Planes y Suscripción    | Mostrar Free, Premium y Super Premium, respetando la lógica existente.                   |
| Documento de Soporte    | Adjuntar documentos y utilizar su contenido como contexto cuando corresponda.            |

## 5. Reglas funcionales importantes

### 5.1 Idioma y traducción

- La aplicación debe poder trabajar con distintos idiomas y, cuando corresponda, detectar el idioma del interlocutor.
- La respuesta debe producirse en el idioma de la conversación.
- Cuando se muestre traducción al español, línea por línea: cada línea en el idioma original y debajo su traducción al español.
- No agrupar primero todo el texto original y después toda la traducción.

### 5.2 Conversación en vivo

- La experiencia prevista no debe depender de un botón Enviar para cada intervención.
- La aplicación debe detectar pausas o el final del turno del interlocutor para gestionar la respuesta.
- Debe existir control para detener la sesión.
- Debe contemplarse la posibilidad de interrumpir la respuesta del copiloto.
- La detección automática de pausas, la latencia y la interrupción requieren pruebas reales en Android.

### 5.3 Contextos de conversación

Orden definido para el selector de contexto:

1. Entrevista de trabajo
2. Negociación comercial
3. Reunión técnica
4. Llamada de ventas
5. Conversación general

## 6. Planes, sesiones y consumo

- Orden de planes: Free → Premium → Super Premium.
- La configuración Free conocida contempla 5 sesiones gratuitas de hasta 20 minutos (1.200 segundos) cada una.
- Se debe permitir iniciar otra sesión mientras queden sesiones gratuitas disponibles.
- El consumo debe reflejar la duración real, sin redondeos que generen diferencias indebidas.
- Se decidió medir el uso de minutos_consumidos con decimales para representar fracciones de minuto, en lugar de crear otra columna de segundos; la columna fue identificada inicialmente como integer y se trabajó en su modificación.

No asumir que la migración de tipo de dato, el cálculo de consumo o el reinicio de sesiones están completamente validados. Verificar esquema actual, precisión, cálculos en Edge Function y actualización visible en la aplicación.

## 7. Estado de avance: implementado, probado y pendiente

La siguiente matriz evita confundir existencia de código con validación funcional. ‘Implementado’ indica que hay evidencia de desarrollo o configuración en el historial; ‘Probado’ se reserva para resultados ejecutados y observados. Cuando no hay evidencia suficiente, se marca como pendiente de validación.

| **Área**                         | **Implementado**                                            | **Probado**                                                                                           | **Pendiente / evidencia necesaria**                                                        |
|----------------------------------|-------------------------------------------------------------|-------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------|
| Proyecto Flutter local           | Sí: proyecto creado en C:\src\pilotlingo_ia.                | Flutter doctor y flutter run en Chrome se ejecutaron correctamente en etapas previas.                 | Validar ejecución Android en dispositivo y estado actual de dependencias.                  |
| Supabase existente               | Sí: backend, Auth, tablas y función ya existen.             | Se han realizado pruebas previas de backend.                                                          | Auditar configuración actual, RLS, permisos y consistencia de datos.                       |
| Autenticación                    | Auth por correo habilitado.                                 | No hay evidencia suficiente de recorrido completo en Android.                                         | Probar registro, login, persistencia, logout y protección de pantallas.                    |
| procesar-audio                   | Edge Function existente y modificada durante el desarrollo. | Se han ejecutado pruebas parciales; no se certifica el flujo completo.                                | Probar audio real, errores, timeout, fallback Gemini y respuesta estructurada.             |
| Planes y sesiones Free           | Lógica y campos de control existentes.                      | Se observó un usuario con sesiones_free_restantes = 0 y demás saldos en 0 tras consumir las sesiones. | Probar límites, reinicio/agotamiento, duración y consistencia entre app y backend.         |
| Consumo por segundos/minutos     | Se trabajó en el cambio de precisión de minutos_consumidos. | Se informó una ejecución SQL exitosa, sin evidencia de validación integral.                           | Confirmar tipo/escala actual y probar acumulación exacta de segundos.                      |
| Adjuntar documentos              | Interfaz/flujo parcial identificado.                        | Se observó que la selección de archivos recientes aparecía vacía.                                     | Implementar o corregir selector de archivos y probar lectura/extracción/uso del documento. |
| Respuesta bilingüe línea a línea | Requisito definido y tratado en el prompt/flujo.            | No consta prueba integral de formato en pantalla.                                                     | Validar respuesta real en varios idiomas y traducción debajo de cada línea.                |
| Detección automática de turnos   | Requisito funcional definido.                               | No consta prueba real completa.                                                                       | Implementar/ajustar VAD o detección de pausa y probar en entorno ruidoso.                  |
| Planes Premium/Super Premium     | Diseño funcional definido.                                  | No consta validación de compra o activación.                                                          | Definir y probar flujo de suscripción, pagos y actualización segura del plan.              |

## 8. Entorno de desarrollo local conocido

- Flutter instalado en C:\src\flutter.
- Flutter 3.50.2 stable y Dart 3.14.2 según la última información registrada.
- Android SDK 36.0.0.
- Android Studio ubicado en C:\Program Files\Android\Android Studio\bin\studio64.exe.
- VS Code utilizado para editar el proyecto.
- flutter pub get se ejecutó correctamente.
- supabase_flutter se añadió durante la configuración; confirmar pubspec.yaml actual.
- La herramienta de compilación para Windows desktop no era necesaria para el objetivo Android; Flutter doctor había señalado Visual Studio como ausente.

## 9. Forma obligatoria de trabajar en futuras conversaciones

1. Solicitar o revisar el archivo completo vigente antes de editarlo, salvo que ya esté disponible en la conversación.
2. No inventar nombres de archivos, columnas, funciones, variables, versiones ni configuraciones.
3. Entregar el archivo completo listo para reemplazar, conservando el resto de funcionalidades.
4. Si se modifica una Edge Function, entregar el archivo completo y los pasos exactos de despliegue.
5. Si se requiere SQL, indicar claramente si es consulta de diagnóstico o modificación; advertir el impacto antes de ejecutar cambios.
6. Dar instrucciones breves, secuenciales y comprobables, preferentemente una tarea por vez.
7. Después de cada cambio, indicar el comando o prueba exacta y esperar el resultado antes de avanzar.
8. Actualizar la matriz de estado: implementado, probado y pendiente.

## 10. Próximos pasos recomendados

1. Auditar tablas, tipos de datos, políticas RLS y funciones de Supabase sin crear un backend nuevo.
2. Reproducir el estado actual de planes/sesiones y validar el consumo con pruebas controladas.
3. Resolver el selector de documentos y probar el flujo de principio a fin.
4. Validar conversación en vivo, detección de pausas, interrupción, configuracion de volumenenes de microfono y respuesta bilingüe en un dispositivo Android.

## 11. Datos que deben actualizarse en cada hito

- Fecha y descripción del cambio.
- Archivos modificados y versión entregada.
- Cambios SQL o de configuración realizados.
- Comandos ejecutados y resultado literal.
- Prueba funcional realizada y resultado observado.
- Errores pendientes y siguiente acción.

Este documento no sustituye al código fuente ni a una auditoría del backend. Su función es preservar contexto, decisiones y criterios de trabajo. La fuente de verdad técnica siempre será el estado actual de los archivos y de Supabase.
