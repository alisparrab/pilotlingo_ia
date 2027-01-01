import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:record/record.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:xml/xml.dart';

import 'reparto_documentos.dart';

const String kSupabaseUrl = 'https://igjpfyvkveljaqqldwii.supabase.co';

const String kSupabasePublishableKey =
    'sb_publishable_N-kRnMn29-lWBZ49_-T-AA_ugM5PstK';

const String kProcesarAudioUrl =
    'https://igjpfyvkveljaqqldwii.supabase.co/functions/v1/procesar-audio';

const String kSincronizarPlanUrl =
    'https://igjpfyvkveljaqqldwii.supabase.co/functions/v1/sincronizar-plan';

// Clave PÚBLICA de RevenueCat para Google Play (empieza con "goog_").
// Está en RevenueCat → Project settings → API keys. NO es secreta.
// Mientras esté vacía, la pantalla de Planes avisa que falta configurarla.
const String kRevenueCatGoogleApiKey = '';

const String kPaqueteAndroid = 'com.pilotlingo.pilotlingo_ia';

// Página pública de la política de privacidad (GitHub Pages del repositorio,
// carpeta docs/). Google Play pide este enlace.
const String kUrlPoliticaPrivacidad =
    'https://alisparrab.github.io/pilotlingo_ia/privacidad.html';
const String kUrlEliminarCuenta =
    'https://alisparrab.github.io/pilotlingo_ia/eliminar-cuenta.html';

// Texto de documentos que se envía en cada consulta. Los límites de los
// planes de pago están en lib/reparto_documentos.dart.
const int kMaxCaracteresDocumentos = 1800; // plan Free
const int kMaxDocsPago = 5;
const int kMaxDocsFree = 1;
const int kMaxMbFree = 5;
const int kMaxMbPago = 15;

// ID de cliente "Web application" creado en Google Cloud Console
// (Google Auth Platform → Clients). Es el mismo que se pega en Supabase
// (Authentication → Sign In / Providers → Google → Client IDs).
// Termina en ".apps.googleusercontent.com". NO es secreto.
const String kGoogleWebClientId = '';

// Dirección a la que vuelven los correos de confirmación y de
// recuperación de contraseña (configurada en AndroidManifest.xml).
const String kAuthRedirectUrl = 'com.pilotlingo.app://login-callback';

final GlobalKey<NavigatorState> kNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: kSupabaseUrl,
    publishableKey: kSupabasePublishableKey,
  );

  // Cuando la persona abre el enlace de "recuperar contraseña" del correo,
  // Supabase la deja dentro de la app con este evento: le pedimos la nueva.
  Supabase.instance.client.auth.onAuthStateChange.listen((data) {
    if (data.event == AuthChangeEvent.passwordRecovery) {
      kNavigatorKey.currentState?.push(
        MaterialPageRoute(builder: (_) => const NuevaContrasenaScreen()),
      );
    }
  });

  runApp(const LingoPilotApp());
}

// ============================================================
// APLICACIÓN
// ============================================================

class LingoPilotApp extends StatelessWidget {
  const LingoPilotApp({super.key});

  @override
  Widget build(BuildContext context) {
    final session = Supabase.instance.client.auth.currentSession;

    return MaterialApp(
      title: 'Pilot Lingo IA',
      navigatorKey: kNavigatorKey,
      debugShowCheckedModeBanner: false,
      theme: temaClaroPilotLingo(),
      home: session == null ? const LoginScreen() : const CopilotScreen(),
    );
  }
}

// ============================================================
// AYUDAS DE AUTENTICACIÓN
// ============================================================

bool _googleIniciado = false;

/// Prepara el inicio con Google una sola vez por ejecución de la app.
Future<void> _asegurarGoogleIniciado() async {
  if (_googleIniciado) return;
  await GoogleSignIn.instance.initialize(serverClientId: kGoogleWebClientId);
  _googleIniciado = true;
}

/// Cierra la sesión en Supabase y también en Google, para que la próxima vez
/// la app vuelva a mostrar la lista de cuentas de Google.
Future<void> cerrarSesionCompleta() async {
  try {
    if (kGoogleWebClientId.isNotEmpty) {
      await _asegurarGoogleIniciado();
      await GoogleSignIn.instance.signOut();
    }
  } catch (_) {
    // Si falla Google, igual cerramos la sesión en Supabase.
  }
  try {
    if (_comprasConfiguradas) await Purchases.logOut();
  } catch (_) {
    // RevenueCat falla si ya era anónimo: no importa.
  }
  await Supabase.instance.client.auth.signOut();
}

/// Traduce al español los errores más comunes de Supabase Auth.
String traducirErrorAuth(AuthException e) {
  switch (e.code) {
    case 'invalid_credentials':
      return 'Correo o contraseña incorrectos.';
    case 'email_not_confirmed':
      return 'Aún no confirmas tu correo. Revisa tu bandeja de entrada.';
    case 'user_already_exists':
    case 'email_exists':
      return 'Ya existe una cuenta con ese correo. Inicia sesión.';
    case 'weak_password':
      return 'La contraseña es muy débil. Usa al menos 6 caracteres.';
    case 'email_address_invalid':
    case 'validation_failed':
      return 'El correo no es válido.';
    case 'over_email_send_rate_limit':
    case 'over_request_rate_limit':
      return 'Demasiados intentos. Espera unos minutos y vuelve a probar.';
    case 'same_password':
      return 'La nueva contraseña debe ser distinta de la anterior.';
    case 'signup_disabled':
      return 'El registro está desactivado por ahora.';
  }
  final msg = e.message.toLowerCase();
  if (msg.contains('invalid login credentials')) {
    return 'Correo o contraseña incorrectos.';
  }
  if (msg.contains('network') || msg.contains('socket')) {
    return 'Sin conexión a internet. Revisa tu red.';
  }
  return 'No se pudo completar el acceso: ${e.message}';
}

// ============================================================
// LOGIN Y REGISTRO
// ============================================================

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isRegister = false;
  bool _loading = false;
  String? _errorMsg;

  void _irAlCopiloto() {
    if (!mounted) return;
    Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute(builder: (_) => const CopilotScreen()));
  }

  Future<void> _submit() async {
    if (_emailController.text.trim().isEmpty ||
        _passwordController.text.trim().isEmpty) {
      setState(() {
        _errorMsg = 'Completa el correo y la contraseña.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _errorMsg = null;
    });

    try {
      final auth = Supabase.instance.client.auth;

      if (_isRegister) {
        final res = await auth.signUp(
          email: _emailController.text.trim(),
          password: _passwordController.text.trim(),
          emailRedirectTo: kAuthRedirectUrl,
        );

        if (!mounted) return;

        // Si Supabase no exige confirmar el correo, ya hay sesión.
        if (res.session != null) {
          _irAlCopiloto();
          return;
        }

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Cuenta creada. Revisa tu correo para confirmarla y luego inicia sesión.',
            ),
          ),
        );
      } else {
        final res = await auth.signInWithPassword(
          email: _emailController.text.trim(),
          password: _passwordController.text.trim(),
        );

        if (res.user != null) _irAlCopiloto();
      }
    } on AuthException catch (e) {
      if (mounted) {
        setState(() => _errorMsg = traducirErrorAuth(e));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = 'Error al autenticar: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _entrarConGoogle() async {
    if (kGoogleWebClientId.isEmpty) {
      setState(() {
        _errorMsg =
            'Falta configurar Google: pega el ID de cliente Web en '
            'kGoogleWebClientId (lib/main.dart).';
      });
      return;
    }

    setState(() {
      _loading = true;
      _errorMsg = null;
    });

    try {
      await _asegurarGoogleIniciado();

      // Muestra la ventana de Android con las cuentas de Google.
      final cuenta = await GoogleSignIn.instance.authenticate();
      final idToken = cuenta.authentication.idToken;

      if (idToken == null) {
        throw const AuthException('Google no devolvió el token de acceso.');
      }

      final res = await Supabase.instance.client.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
      );

      if (res.user != null) _irAlCopiloto();
    } on GoogleSignInException catch (e) {
      if (!mounted) return;
      if (e.code == GoogleSignInExceptionCode.canceled) {
        // La persona cerró la ventana de Google: no es un error.
        return;
      }
      setState(() {
        _errorMsg =
            'No se pudo entrar con Google (${e.code.name}). '
            '${e.description ?? ''}';
      });
    } on AuthException catch (e) {
      if (mounted) {
        setState(() => _errorMsg = traducirErrorAuth(e));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = 'No se pudo entrar con Google: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _olvideContrasena() async {
    final correoController = TextEditingController(
      text: _emailController.text.trim(),
    );

    final correo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Recuperar contraseña'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Te enviaremos un correo con un enlace. Ábrelo desde este '
              'celular para crear una contraseña nueva.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: correoController,
              keyboardType: TextInputType.emailAddress,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Correo electrónico',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(correoController.text.trim()),
            child: const Text('Enviar enlace'),
          ),
        ],
      ),
    );

    correoController.dispose();
    if (correo == null || correo.isEmpty || !mounted) return;

    setState(() {
      _loading = true;
      _errorMsg = null;
    });

    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(
        correo,
        redirectTo: kAuthRedirectUrl,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Listo. Si el correo tiene una cuenta, te llegará el enlace en unos minutos.',
          ),
        ),
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _errorMsg = traducirErrorAuth(e));
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = 'No se pudo enviar el correo: $e');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            const SizedBox(height: 24),
            Center(
              child: Image.asset('assets/logo.png', width: 140, height: 140),
            ),
            const SizedBox(height: 8),
            const Center(
              child: Text.rich(
                TextSpan(
                  text: 'Pilot Lingo ',
                  children: [
                    TextSpan(
                      text: 'IA',
                      style: TextStyle(color: kColorTurquesa),
                    ),
                  ],
                ),
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: kColorAzulOscuro,
                ),
              ),
            ),
            const SizedBox(height: 6),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                'Tu asistente discreto en tiempo real para entrevistas y '
                'reuniones en otros idiomas. Pilot traduce y sugiere '
                'respuestas de acuerdo al contexto y tus necesidades.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, color: Color(0xFF4B6575)),
              ),
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
              decoration: const BoxDecoration(
                color: kColorFondoClaro,
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 54,
                    child: OutlinedButton.icon(
                      onPressed: _loading ? null : _entrarConGoogle,
                      icon: const Text(
                        'G',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF4285F4),
                        ),
                      ),
                      label: const Text(
                        'Continuar con Google',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: kColorAzulOscuro,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFFD5E3E9)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Row(
                    children: [
                      Expanded(child: Divider(color: Color(0xFFD5E3E9))),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          'o con tu correo',
                          style: TextStyle(color: Color(0xFF5A7080)),
                        ),
                      ),
                      Expanded(child: Divider(color: Color(0xFFD5E3E9))),
                    ],
                  ),
                  const SizedBox(height: 18),
                  TextField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Correo electrónico',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passwordController,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Contraseña'),
                  ),
                  if (!_isRegister)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: _loading ? null : _olvideContrasena,
                        child: const Text('¿Olvidaste tu contraseña?'),
                      ),
                    ),
                  if (_errorMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _errorMsg!,
                      style: const TextStyle(color: Color(0xFFC0392B)),
                    ),
                  ],
                  const SizedBox(height: 16),
                  BotonPrincipalVerde(
                    texto: _loading
                        ? 'Procesando...'
                        : (_isRegister ? 'Crear cuenta' : 'Iniciar sesión'),
                    icono: _isRegister ? Icons.person_add_alt : Icons.login,
                    onPressed: _loading ? null : _submit,
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _loading
                        ? null
                        : () {
                            setState(() {
                              _isRegister = !_isRegister;
                              _errorMsg = null;
                            });
                          },
                    child: Text(
                      _isRegister
                          ? '¿Ya tienes cuenta? Inicia sesión'
                          : '¿No tienes cuenta? Regístrate',
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: () => launchUrl(
                      Uri.parse(kUrlPoliticaPrivacidad),
                      mode: LaunchMode.externalApplication,
                    ),
                    child: const Text(
                      'Política de privacidad',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// NUEVA CONTRASEÑA (desde el enlace de recuperación)
// ============================================================

class NuevaContrasenaScreen extends StatefulWidget {
  const NuevaContrasenaScreen({super.key});

  @override
  State<NuevaContrasenaScreen> createState() => _NuevaContrasenaScreenState();
}

class _NuevaContrasenaScreenState extends State<NuevaContrasenaScreen> {
  final _passController = TextEditingController();
  final _pass2Controller = TextEditingController();
  bool _loading = false;
  String? _errorMsg;

  Future<void> _guardar() async {
    final pass = _passController.text.trim();
    if (pass.length < 6) {
      setState(() => _errorMsg = 'Usa al menos 6 caracteres.');
      return;
    }
    if (pass != _pass2Controller.text.trim()) {
      setState(() => _errorMsg = 'Las contraseñas no coinciden.');
      return;
    }

    setState(() {
      _loading = true;
      _errorMsg = null;
    });

    try {
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(password: pass),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Contraseña actualizada.')));
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const CopilotScreen()),
        (route) => false,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _errorMsg = traducirErrorAuth(e));
    } catch (e) {
      if (mounted) setState(() => _errorMsg = 'No se pudo guardar: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _passController.dispose();
    _pass2Controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nueva contraseña')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text('Escribe tu nueva contraseña.'),
          const SizedBox(height: 16),
          TextField(
            controller: _passController,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Nueva contraseña',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass2Controller,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Repite la contraseña',
              border: OutlineInputBorder(),
            ),
          ),
          if (_errorMsg != null) ...[
            const SizedBox(height: 12),
            Text(_errorMsg!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _loading ? null : _guardar,
            child: Text(_loading ? 'Guardando...' : 'Guardar contraseña'),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// PLANES Y COMPRAS (Google Play + RevenueCat)
// ============================================================

class PlanPago {
  final String id; // ID del producto en Google Play = plan_actual
  final String nombre;
  final int horas;
  final String precioReferencia; // se muestra si Google Play no responde

  const PlanPago({
    required this.id,
    required this.nombre,
    required this.horas,
    required this.precioReferencia,
  });
}

// Plan Free: sesiones gratis y duración máxima de cada una. El servidor
// controla los mismos valores (SQL 2026-12-25 y cobrar_tiempo_sesion).
const int kSesionesFree = 4;
const int kMinutosSesionFree = 20;

// Paquetes aprobados el 25 de diciembre de 2026: pago único, sin
// renovación. Cada compra suma sus horas al saldo y las horas no vencen.
// Las horas deben coincidir con las de la Edge Function sincronizar-plan.
// El id es el del producto integrado (no suscripción) en Google Play.
const List<PlanPago> kPlanesPago = [
  PlanPago(
    id: 'premium',
    nombre: 'Premium',
    horas: 10,
    precioReferencia: 'US\$ 5,99',
  ),
  PlanPago(
    id: 'super_premium',
    nombre: 'Super Premium',
    horas: 120,
    precioReferencia: 'US\$ 59,90',
  ),
];

PlanPago? buscarPlanPago(String? id) {
  for (final p in kPlanesPago) {
    if (p.id == id) return p;
  }
  return null;
}

String nombrePlan(String? id) {
  if (id == null || id == 'free') return 'Free';
  final plan = buscarPlanPago(id);
  if (plan != null) return plan.nombre;
  // Planes antiguos (premium_mensual, super_premium_anual, ...).
  if (id.startsWith('super_premium')) return 'Super Premium';
  if (id.startsWith('premium')) return 'Premium';
  return id;
}

String formatearFecha(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final f = DateTime.tryParse(iso)?.toLocal();
  if (f == null) return '';
  String dos(int n) => n.toString().padLeft(2, '0');
  return '${dos(f.day)}/${dos(f.month)}/${f.year}';
}

bool _comprasConfiguradas = false;

/// Conecta RevenueCat con el usuario de Supabase, para que cada compra
/// quede a nombre de su id (el mismo usuario_id de usuarios_planes).
Future<void> configurarCompras(String usuarioId) async {
  if (kRevenueCatGoogleApiKey.isEmpty || usuarioId.isEmpty) return;
  if (!Platform.isAndroid) return;

  try {
    if (!_comprasConfiguradas) {
      final config = PurchasesConfiguration(kRevenueCatGoogleApiKey)
        ..appUserID = usuarioId;
      await Purchases.configure(config);
      _comprasConfiguradas = true;
    } else {
      await Purchases.logIn(usuarioId);
    }
  } catch (e) {
    debugPrint('[COMPRAS] No se pudo configurar RevenueCat: $e');
  }
}

/// Pide al servidor que actualice usuarios_planes con lo pagado.
Future<bool> sincronizarPlanServidor() async {
  final token = Supabase.instance.client.auth.currentSession?.accessToken;
  if (token == null) return false;

  try {
    final r = await http
        .post(
          Uri.parse(kSincronizarPlanUrl),
          headers: {
            'apikey': kSupabasePublishableKey,
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: '{}',
        )
        .timeout(const Duration(seconds: 20));
    debugPrint('[COMPRAS] sincronizar-plan ${r.statusCode}: ${r.body}');
    return r.statusCode == 200;
  } catch (e) {
    debugPrint('[COMPRAS] sincronizar-plan falló: $e');
    return false;
  }
}

class PlanesScreen extends StatefulWidget {
  final Map<String, dynamic>? planData;

  const PlanesScreen({super.key, required this.planData});

  @override
  State<PlanesScreen> createState() => _PlanesScreenState();
}

class _PlanesScreenState extends State<PlanesScreen> {
  bool _cargando = true;
  bool _comprando = false;
  String? _aviso;
  final Map<String, Package> _paquetes = {};

  String get _planActual =>
      (widget.planData?['plan_actual'] ?? 'free').toString().toLowerCase();

  @override
  void initState() {
    super.initState();
    _cargarProductos();
  }

  Future<void> _cargarProductos() async {
    if (kRevenueCatGoogleApiKey.isEmpty) {
      setState(() {
        _cargando = false;
        _aviso =
            'Las compras aún no están configuradas: falta pegar la clave '
            'de RevenueCat en kRevenueCatGoogleApiKey (lib/main.dart).';
      });
      return;
    }

    try {
      await configurarCompras(
        Supabase.instance.client.auth.currentUser?.id ?? '',
      );
      final ofertas = await Purchases.getOfferings();
      final paquetes = ofertas.current?.availablePackages ?? const <Package>[];

      for (final paquete in paquetes) {
        final id = paquete.storeProduct.identifier.split(':').first;
        if (buscarPlanPago(id) != null) _paquetes[id] = paquete;
      }

      if (!mounted) return;
      setState(() {
        _cargando = false;
        if (_paquetes.isEmpty) {
          _aviso =
              'Google Play todavía no muestra los planes. Revisa que estén '
              'creados en Play Console y en la oferta actual de RevenueCat.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _aviso = 'No se pudieron cargar los planes de Google Play: $e';
      });
    }
  }

  Future<void> _comprar(PlanPago plan) async {
    final paquete = _paquetes[plan.id];
    if (paquete == null) return;

    setState(() {
      _comprando = true;
      _aviso = null;
    });

    try {
      await Purchases.purchase(PurchaseParams.package(paquete));
      await sincronizarPlanServidor();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '¡Gracias! Se sumaron ${plan.horas} horas a tu saldo.',
          ),
        ),
      );
      Navigator.of(context).pop(true);
    } on PlatformException catch (e) {
      final codigo = PurchasesErrorHelper.getErrorCode(e);
      if (!mounted) return;
      setState(() {
        if (codigo == PurchasesErrorCode.purchaseCancelledError) {
          _aviso = null;
        } else if (codigo == PurchasesErrorCode.paymentPendingError) {
          _aviso =
              'El pago quedó pendiente. Tus horas se sumarán cuando Google lo confirme.';
        } else {
          _aviso = 'No se pudo completar la compra: ${e.message}';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _aviso = 'No se pudo completar la compra: $e');
      }
    } finally {
      if (mounted) setState(() => _comprando = false);
    }
  }

  /// Vuelve a revisar las compras por si alguna no se sumó (sin internet,
  /// pago pendiente ya aprobado, etc.).
  Future<void> _revisarCompras() async {
    setState(() {
      _comprando = true;
      _aviso = null;
    });
    try {
      await Purchases.syncPurchasesForResult();
      final ok = await sincronizarPlanServidor();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Compras revisadas. Tu saldo está al día.'
                : 'No se pudo revisar. Intenta de nuevo.',
          ),
        ),
      );
      if (ok) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _aviso = 'No se pudieron revisar: $e');
    } finally {
      if (mounted) setState(() => _comprando = false);
    }
  }

  Widget _tarjetaPlanActual() {
    final datos = widget.planData;
    final esFree = _planActual == 'free';
    final total = (datos?['minutos_bolsa_totales'] as num?)?.toDouble() ?? 0;
    final usados = (datos?['minutos_consumidos'] as num?)?.toDouble() ?? 0;
    final restantes = (total - usados).clamp(0.0, total);

    String detalle;
    if (esFree) {
      final sesiones =
          (datos?['sesiones_free_restantes'] as num?)?.toInt() ?? 0;
      detalle =
          'Te quedan $sesiones de $kSesionesFree sesiones gratis de '
          '$kMinutosSesionFree minutos.';
    } else {
      detalle =
          'Te quedan ${(restantes / 60).toStringAsFixed(1)} de '
          '${(total / 60).toStringAsFixed(0)} horas compradas.';
    }

    return Card(
      color: const Color(0xFFEAF7FA),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tu plan actual',
              style: TextStyle(color: Color(0xFF4B6575)),
            ),
            const SizedBox(height: 4),
            Text(
              nombrePlan(_planActual),
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(detalle),
            if (!esFree && total > 0) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: total == 0 ? 0 : (restantes / total).clamp(0.0, 1.0),
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tarjetaPlan(PlanPago plan) {
    final paquete = _paquetes[plan.id];
    final esActual = plan.id == _planActual;
    final precio = paquete?.storeProduct.priceString ?? plan.precioReferencia;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: esActual ? kColorTurquesa : kColorBorde,
          width: esActual ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    plan.nombre,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (esActual)
                  const Chip(
                    label: Text('Tu plan'),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${plan.horas} horas de copiloto',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            Text(
              '$precio · pago único',
              style: const TextStyle(color: Color(0xFF4B6575)),
            ),
            const SizedBox(height: 10),
            ElevatedButton(
              onPressed: (paquete == null || _comprando)
                  ? null
                  : () => _comprar(plan),
              child: Text(paquete == null ? 'No disponible aún' : 'Comprar'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Planes')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _tarjetaPlanActual(),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              title: const Text(
                'Free',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: const Text(
                '$kSesionesFree sesiones de $kMinutosSesionFree minutos cada '
                'una, gratis.',
              ),
              trailing: _planActual == 'free'
                  ? const Chip(
                      label: Text('Tu plan'),
                      visualDensity: VisualDensity.compact,
                    )
                  : null,
            ),
          ),
          if (_cargando)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            for (final plan in kPlanesPago) _tarjetaPlan(plan),
          if (_aviso != null) ...[
            const SizedBox(height: 8),
            Text(_aviso!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 12),
          const Text(
            'Se paga una sola vez con tu cuenta de Google Play, sin '
            'renovación automática. Las horas se suman a tu saldo y no '
            'vencen: se descuentan solo mientras usas el copiloto.',
            style: TextStyle(fontSize: 12, color: Color(0xFF5A7080)),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: (_comprando || kRevenueCatGoogleApiKey.isEmpty)
                  ? null
                  : _revisarCompras,
              child: const Text('¿No se sumaron tus horas? Revisar compras'),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// PREGUNTAS FRECUENTES (FAQ) Y RESPUESTA RÁPIDA LOCAL
// ============================================================

// Porcentaje mínimo de palabras de la pregunta FAQ que deben aparecer en
// lo que dijo el interlocutor para usar la respuesta guardada.
const double kUmbralCoincidenciaFaq = 0.60;

class FaqItem {
  String pregunta; // en el idioma de la conversación
  String preguntaEs;
  String estrategiaEs;
  List<Map<String, String>> lineas; // {'respuesta', 'espanol'}

  FaqItem({
    required this.pregunta,
    required this.preguntaEs,
    required this.estrategiaEs,
    required this.lineas,
  });

  factory FaqItem.fromServidor(Map<String, dynamic> json) {
    final lineas = <Map<String, String>>[];
    final raw = json['respuesta_bilingue_lineas'];
    if (raw is List) {
      for (final l in raw) {
        if (l is Map) {
          lineas.add({
            'respuesta': (l['linea_respuesta'] ?? '').toString(),
            'espanol': (l['traduccion_linea_es'] ?? '').toString(),
          });
        }
      }
    }
    return FaqItem(
      pregunta: (json['pregunta'] ?? '').toString(),
      preguntaEs: (json['pregunta_es'] ?? '').toString(),
      estrategiaEs: (json['estrategia_es'] ?? '').toString(),
      lineas: lineas,
    );
  }

  FaqItem copia() => FaqItem(
    pregunta: pregunta,
    preguntaEs: preguntaEs,
    estrategiaEs: estrategiaEs,
    lineas: [for (final l in lineas) Map<String, String>.from(l)],
  );
}

// Palabras vacías: no cuentan para la coincidencia.
const Set<String> _palabrasVacias = {
  // inglés
  'the', 'is', 'a', 'an', 'you', 'your', 'in', 'to', 'of', 'and', 'or',
  'are', 'do', 'does', 'did', 'can', 'could', 'would', 'will', 'me', 'my',
  'i', 'we', 'us', 'our', 'it', 'its', 'this', 'that', 'for', 'on', 'at',
  'with', 'be', 'so',
  // español
  'el', 'la', 'los', 'las', 'un', 'una', 'unos', 'unas', 'de', 'del', 'en',
  'y', 'o', 'que', 'qué', 'es', 'tu', 'tus', 'su', 'sus', 'te', 'se',
  'al', 'por', 'para', 'con', 'mi', 'lo', 'le', 'nos', 'usted',
};

/// Minúsculas y sin signos de puntuación.
List<String> palabrasNormalizadas(String texto) {
  return texto
      .toLowerCase()
      .replaceAll(RegExp(r"[^\p{L}\p{N}\s']", unicode: true), ' ')
      .replaceAll("'", '')
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
}

/// Minúsculas, sin signos de puntuación y sin palabras vacías.
List<String> palabrasClave(String texto) =>
    palabrasNormalizadas(texto)
        .where((p) => !_palabrasVacias.contains(p))
        .toList();

/// Busca la pregunta FAQ que más se parece a lo que dijo el interlocutor.
/// Devuelve null si ninguna alcanza el umbral.
FaqItem? buscarFaqCoincidente(String transcripcion, List<FaqItem> faq) {
  final dichas = palabrasNormalizadas(transcripcion).toSet();
  if (dichas.isEmpty) return null;

  FaqItem? mejor;
  double mejorPuntaje = 0;
  for (final item in faq) {
    if (item.lineas.isEmpty) continue;
    var claves = palabrasClave(item.pregunta).toSet();
    // Preguntas muy cortas ("Tell me about yourself"): se usan todas
    // sus palabras para no coincidir con cualquier frase.
    if (claves.length < 3) claves = palabrasNormalizadas(item.pregunta).toSet();
    if (claves.isEmpty) continue;
    final coinciden = claves.where(dichas.contains).length;
    final puntaje = coinciden / claves.length;
    if (puntaje > mejorPuntaje) {
      mejorPuntaje = puntaje;
      mejor = item;
    }
  }
  debugPrint(
    '[FAQ] mejor coincidencia ${(mejorPuntaje * 100).toStringAsFixed(0)} %',
  );
  return mejorPuntaje >= kUmbralCoincidenciaFaq ? mejor : null;
}

// Máximo de preguntas en el Ensayo rápido, contando las agregadas a mano.
const int kMaxPreguntasFaq = 20;

/// Llama a procesar-audio con una acción corta (sin audio) y devuelve el
/// JSON de respuesta, o null si algo falla.
Future<Map<String, dynamic>?> llamarAccionCopiloto(
  Map<String, dynamic> cuerpo, {
  Duration espera = const Duration(seconds: 45),
}) async {
  final sesion = Supabase.instance.client.auth.currentSession;
  if (sesion == null) return null;

  try {
    final r = await http
        .post(
          Uri.parse(kProcesarAudioUrl),
          headers: {
            'Content-Type': 'application/json',
            'apikey': kSupabasePublishableKey,
            'Authorization': 'Bearer ${sesion.accessToken}',
          },
          body: jsonEncode({'usuario_id': sesion.user.id, ...cuerpo}),
        )
        .timeout(espera);

    if (r.statusCode != 200) {
      debugPrint('[${cuerpo['accion']}] servidor ${r.statusCode}: ${r.body}');
      return null;
    }
    final data = jsonDecode(r.body);
    return data is Map ? Map<String, dynamic>.from(data) : null;
  } catch (e) {
    debugPrint('[${cuerpo['accion']}] falló: $e');
    return null;
  }
}

/// Pide al servidor las 10 preguntas frecuentes de la sesión y el idioma
/// de la conversación (según las notas).
Future<({List<FaqItem> preguntas, String idioma})?>
solicitarPreguntasFrecuentes({
  required String contexto,
  required String notas,
  required String documentos,
}) async {
  final data = await llamarAccionCopiloto({
    'accion': 'preparar_faq',
    'contexto': contexto,
    'notas_usuario': notas,
    'documentos_contexto': documentos,
  });
  final lista = data?['preguntas'];
  if (lista is! List) return null;
  return (
    preguntas: [
      for (final q in lista)
        if (q is Map) FaqItem.fromServidor(Map<String, dynamic>.from(q)),
    ],
    idioma: (data?['idioma'] ?? '').toString().trim(),
  );
}

/// Pide al servidor el resumen de un documento largo. null si falla.
Future<String?> solicitarResumenDocumento({
  required String nombre,
  required String texto,
  required int limite,
}) async {
  final data = await llamarAccionCopiloto({
    'accion': 'resumir_documento',
    'nombre_documento': nombre,
    'texto': texto.length > kMaxCaracteresAResumir
        ? texto.substring(0, kMaxCaracteresAResumir)
        : texto,
    'max_caracteres': limite,
  }, espera: const Duration(seconds: 55));
  final resumen = (data?['resumen'] ?? '').toString().trim();
  return resumen.isEmpty ? null : resumen;
}

// ------------------------------------------------------------
// ENSAYO RÁPIDO: ver y editar las preguntas antes de empezar
// ------------------------------------------------------------

/// Un campo editable del ensayo con su controlador y su foco.
class _CampoEnsayo {
  final TextEditingController control;
  final FocusNode foco = FocusNode();
  String ultimoValor; // valor al entrar al campo (para saber si cambió)
  bool traduciendo = false;

  _CampoEnsayo(String valor)
    : control = TextEditingController(text: valor),
      ultimoValor = valor;

  void liberar() {
    control.dispose();
    foco.dispose();
  }
}

/// Los campos de una pregunta del ensayo.
class _CamposPregunta {
  final _CampoEnsayo pregunta;
  final _CampoEnsayo estrategia;
  final List<_CampoEnsayo> respuestas;
  final List<_CampoEnsayo> espanol;

  _CamposPregunta(FaqItem item)
    : pregunta = _CampoEnsayo(item.pregunta),
      estrategia = _CampoEnsayo(item.estrategiaEs),
      respuestas = [
        for (final l in item.lineas) _CampoEnsayo(l['respuesta'] ?? ''),
      ],
      espanol = [for (final l in item.lineas) _CampoEnsayo(l['espanol'] ?? '')];

  Iterable<_CampoEnsayo> get todos => [
    pregunta,
    estrategia,
    ...respuestas,
    ...espanol,
  ];
}

class EnsayoRapidoScreen extends StatefulWidget {
  final List<FaqItem> faq;
  final String idioma; // idioma de la conversación ('' si no se sabe)
  final String contexto;
  final String notas;
  final String documentos;

  const EnsayoRapidoScreen({
    super.key,
    required this.faq,
    required this.idioma,
    required this.contexto,
    required this.notas,
    required this.documentos,
  });

  @override
  State<EnsayoRapidoScreen> createState() => _EnsayoRapidoScreenState();
}

class _EnsayoRapidoScreenState extends State<EnsayoRapidoScreen> {
  late final List<FaqItem> _faq = [for (final f in widget.faq) f.copia()];
  final List<_CamposPregunta> _campos = [];
  final Set<Future<void>> _pendientes = {};
  bool _agregando = false;
  bool _guardando = false;

  String get _idioma => widget.idioma.isEmpty ? 'inglés' : widget.idioma;

  @override
  void initState() {
    super.initState();
    for (final item in _faq) {
      _campos.add(_crearCampos(item));
    }
  }

  @override
  void dispose() {
    for (final c in _campos) {
      for (final campo in c.todos) {
        campo.liberar();
      }
    }
    super.dispose();
  }

  _CamposPregunta _crearCampos(FaqItem item) {
    final c = _CamposPregunta(item);

    // La pregunta: al salir, se actualiza su versión en español.
    _alSalir(c.pregunta, (texto) async {
      item.pregunta = texto;
      final es = await _traducir(c.pregunta, texto, 'español');
      if (es != null) item.preguntaEs = es;
    });
    _alSalir(c.estrategia, (texto) async => item.estrategiaEs = texto);

    for (int i = 0; i < item.lineas.length; i++) {
      final respuesta = c.respuestas[i];
      final espanol = c.espanol[i];

      // Se editó la frase en el idioma de la conversación -> español.
      _alSalir(respuesta, (texto) async {
        item.lineas[i]['respuesta'] = texto;
        final es = await _traducir(espanol, texto, 'español');
        if (es != null) {
          item.lineas[i]['espanol'] = es;
          espanol.control.text = es;
          espanol.ultimoValor = es;
        }
      });

      // Se editó la traducción al español -> idioma de la conversación.
      _alSalir(espanol, (texto) async {
        item.lineas[i]['espanol'] = texto;
        final ext = await _traducir(respuesta, texto, _idioma);
        if (ext != null) {
          item.lineas[i]['respuesta'] = ext;
          respuesta.control.text = ext;
          respuesta.ultimoValor = ext;
        }
      });
    }
    return c;
  }

  /// Ejecuta [alCambiar] cuando la persona sale del campo y el texto cambió.
  void _alSalir(_CampoEnsayo campo, Future<void> Function(String) alCambiar) {
    campo.foco.addListener(() {
      if (campo.foco.hasFocus) return;
      final texto = campo.control.text.trim();
      if (texto.isEmpty || texto == campo.ultimoValor.trim()) return;
      campo.ultimoValor = texto;
      final tarea = alCambiar(texto);
      _pendientes.add(tarea);
      tarea.whenComplete(() => _pendientes.remove(tarea));
    });
  }

  /// Traduce [texto] al [destino] mostrando "Traduciendo…" en [campoDestino].
  Future<String?> _traducir(
    _CampoEnsayo campoDestino,
    String texto,
    String destino,
  ) async {
    if (mounted) setState(() => campoDestino.traduciendo = true);
    final data = await llamarAccionCopiloto({
      'accion': 'traducir',
      'texto': texto,
      'idioma_destino': destino,
    }, espera: const Duration(seconds: 30));
    final traduccion = (data?['traduccion'] ?? '').toString().trim();
    if (!mounted) return traduccion.isEmpty ? null : traduccion;
    setState(() => campoDestino.traduciendo = false);
    if (traduccion.isEmpty) {
      _aviso('No se pudo traducir. Puedes editar la traducción a mano.');
      return null;
    }
    return traduccion;
  }

  void _aviso(String texto) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(texto)));
  }

  Future<void> _agregarPregunta() async {
    if (_faq.length >= kMaxPreguntasFaq) {
      _aviso('Ya tienes $kMaxPreguntasFaq preguntas, el máximo permitido.');
      return;
    }

    final control = TextEditingController();
    final pregunta = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Agregar pregunta'),
        content: TextField(
          controller: control,
          autofocus: true,
          minLines: 1,
          maxLines: 3,
          maxLength: 300,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Escríbela en español o en el idioma de la conversación',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(control.text.trim()),
            child: const Text('Preparar respuesta'),
          ),
        ],
      ),
    );
    control.dispose();
    if (pregunta == null || pregunta.isEmpty || !mounted) return;

    setState(() => _agregando = true);
    final data = await llamarAccionCopiloto({
      'accion': 'responder_pregunta',
      'pregunta': pregunta,
      'idioma_conversacion': widget.idioma,
      'contexto': widget.contexto,
      'notas_usuario': widget.notas,
      'documentos_contexto': widget.documentos,
    });
    if (!mounted) return;

    final item = data == null ? null : FaqItem.fromServidor(data);
    setState(() {
      _agregando = false;
      if (item != null && item.pregunta.isNotEmpty && item.lineas.isNotEmpty) {
        _faq.add(item);
        _campos.add(_crearCampos(item));
      }
    });
    _aviso(
      item != null && item.lineas.isNotEmpty
          ? 'Pregunta agregada al final de la lista.'
          : 'No se pudo preparar la respuesta. Intenta de nuevo.',
    );
  }

  Future<void> _guardar() async {
    FocusScope.of(context).unfocus();
    setState(() => _guardando = true);
    // Espera un instante a que arranquen las traducciones del último campo.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    while (_pendientes.isNotEmpty) {
      await Future.wait(_pendientes.toList());
    }
    if (!mounted) return;
    // Guarda también lo escrito aunque no se haya salido del campo.
    for (int k = 0; k < _faq.length; k++) {
      final item = _faq[k];
      final c = _campos[k];
      item.pregunta = c.pregunta.control.text.trim();
      item.estrategiaEs = c.estrategia.control.text.trim();
      for (int i = 0; i < item.lineas.length; i++) {
        item.lineas[i]['respuesta'] = c.respuestas[i].control.text.trim();
        item.lineas[i]['espanol'] = c.espanol[i].control.text.trim();
      }
    }
    Navigator.of(context).pop(_faq);
  }

  /// Indicador pequeño mientras se traduce un campo.
  Widget? _indicadorTraduccion(_CampoEnsayo campo) => campo.traduciendo
      ? const Padding(
          padding: EdgeInsets.all(10),
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        )
      : null;

  /// Campo de la estrategia, con su título ESTRATEGIA encima (no dentro
  /// del borde, para que no se corte).
  Widget _campoEstrategia(_CampoEnsayo campo) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 2, bottom: 6),
          child: Text(
            'ESTRATEGIA',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.3,
              color: Color(0xFF4B6575),
            ),
          ),
        ),
        TextField(
          controller: campo.control,
          focusNode: campo.foco,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(isDense: true),
        ),
      ],
    );
  }

  /// Una línea del bloque de respuestas: sin borde ni título.
  Widget _lineaBloque(_CampoEnsayo campo, {required bool espanol}) {
    return TextField(
      controller: campo.control,
      focusNode: campo.foco,
      minLines: 1,
      maxLines: 4,
      style: espanol
          ? const TextStyle(
              fontSize: 14,
              color: Color(0xFF5A7080),
              fontStyle: FontStyle.italic,
            )
          : const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: kColorAzulOscuro,
            ),
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(vertical: 4),
        suffixIcon: _indicadorTraduccion(campo),
      ),
    );
  }

  /// Las respuestas y sus traducciones, juntas en un solo bloque.
  Widget _bloqueRespuestas(FaqItem item, _CamposPregunta c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FBFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD5E3E9)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < item.lineas.length; i++) ...[
            if (i > 0) const Divider(height: 14, color: Color(0xFFE3ECF0)),
            _lineaBloque(c.respuestas[i], espanol: false),
            _lineaBloque(c.espanol[i], espanol: true),
          ],
        ],
      ),
    );
  }

  Widget _tarjeta(int indice) {
    final item = _faq[indice];
    final c = _campos[indice];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kColorBorde),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          leading: CircleAvatar(
            radius: 15,
            backgroundColor: kColorTurquesa,
            child: Text(
              '${indice + 1}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          title: Text(
            c.pregunta.control.text,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: kColorAzulOscuro,
            ),
          ),
          subtitle: item.preguntaEs.isEmpty
              ? null
              : Text(
                  item.preguntaEs,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF5A7080),
                  ),
                ),
          children: [
            _campoEstrategia(c.estrategia),
            if (item.lineas.isNotEmpty) ...[
              const SizedBox(height: 14),
              _bloqueRespuestas(item, c),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => reportarRespuestaIa(
                  context,
                  origen: 'ensayo',
                  contenido: {
                    'idioma': _idioma,
                    'pregunta': item.pregunta,
                    'estrategia': item.estrategiaEs,
                    'lineas': item.lineas,
                  },
                ),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF5A7080),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.flag_outlined, size: 16),
                label: const Text('Reportar', style: TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lleno = _faq.length >= kMaxPreguntasFaq;
    return Scaffold(
      appBar: AppBar(title: const Text('Ensayo rápido')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          const Text(
            'Estas son las preguntas que probablemente te harán. Léelas en '
            'voz alta para ensayar y toca cualquiera para editarla. Si cambias '
            'una respuesta, su traducción se actualiza al salir del recuadro '
            '(y al revés). Si en vivo te hacen una parecida, verás su '
            'respuesta al instante.',
            style: TextStyle(color: Color(0xFF4B6575), height: 1.4),
          ),
          const SizedBox(height: 14),
          for (int i = 0; i < _faq.length; i++) _tarjeta(i),
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: (_agregando || lleno || _guardando)
                ? null
                : _agregarPregunta,
            icon: _agregando
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add),
            label: Text(
              _agregando
                  ? 'Preparando respuesta…'
                  : lleno
                  ? 'Máximo $kMaxPreguntasFaq preguntas'
                  : 'Agregar pregunta (${_faq.length}/$kMaxPreguntasFaq)',
            ),
          ),
          const SizedBox(height: 12),
          BotonPrincipalVerde(
            texto: _guardando ? 'Guardando…' : 'Guardar cambios',
            icono: Icons.check,
            onPressed: (_guardando || _agregando) ? null : _guardar,
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------
// Colores y botón de la marca (logo: gato piloto)
// ------------------------------------------------------------

const Color kColorTurquesa = Color(0xFF1A9FB6);
const Color kColorTurquesaTexto = Color(0xFF137F93);
const Color kColorAzulOscuro = Color(0xFF163343);
const Color kColorVerde = Color(0xFF81D130);
const Color kColorVerdeSombra = Color(0xFF5FA31C);
const Color kColorFondoClaro = Color(0xFFF4F8FA);
const Color kColorBorde = Color(0xFFE3ECF0);

/// Tema claro de la app (todas las pantallas menos la de en vivo).
ThemeData temaClaroPilotLingo() {
  final bordeCampo = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: const BorderSide(color: Color(0xFFD5E3E9)),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: kColorTurquesa,
      primary: kColorTurquesaTexto,
      surface: Colors.white,
    ),
    scaffoldBackgroundColor: kColorFondoClaro,
    appBarTheme: const AppBarTheme(
      backgroundColor: kColorFondoClaro,
      foregroundColor: kColorAzulOscuro,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        color: kColorAzulOscuro,
      ),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kColorBorde),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFF8FBFC),
      border: bordeCampo,
      enabledBorder: bordeCampo,
      focusedBorder: bordeCampo.copyWith(
        borderSide: const BorderSide(color: kColorTurquesa, width: 1.6),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: kColorVerde,
        foregroundColor: kColorAzulOscuro,
        elevation: 0,
        minimumSize: const Size(64, 48),
        textStyle: const TextStyle(fontWeight: FontWeight.w800),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kColorTurquesaTexto,
        minimumSize: const Size(64, 48),
        side: const BorderSide(color: kColorTurquesa, width: 1.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: kColorTurquesaTexto),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: kColorAzulOscuro,
    ),
  );
}

class BotonPrincipalVerde extends StatelessWidget {
  final String texto;
  final IconData icono;
  final VoidCallback? onPressed;

  const BotonPrincipalVerde({
    super.key,
    required this.texto,
    required this.icono,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final activo = onPressed != null;
    return Container(
      height: 60,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: activo
            ? const [BoxShadow(color: kColorVerdeSombra, offset: Offset(0, 4))]
            : null,
      ),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icono, size: 22),
        label: Text(
          texto,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: kColorVerde,
          foregroundColor: kColorAzulOscuro,
          disabledBackgroundColor: const Color(0xFFD9E6DD),
          elevation: 0,
          minimumSize: const Size.fromHeight(60),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
    );
  }
}

// ============================================================
// REPORTAR RESPUESTAS DE LA IA Y AVISO DE AUDIO (reglas de Google Play)
// ============================================================

const List<String> kMotivosReporte = [
  'Ofensiva o inapropiada',
  'Incorrecta o engañosa',
  'Peligrosa o dañina',
  'Otro motivo',
];

/// Abre el formulario para reportar una respuesta de la IA. El reporte se
/// guarda en la tabla reportes_ia de Supabase sin salir de la app.
Future<void> reportarRespuestaIa(
  BuildContext context, {
  required String origen, // 'en_vivo' o 'ensayo'
  required Map<String, dynamic> contenido,
}) async {
  final usuario = Supabase.instance.client.auth.currentUser;
  if (usuario == null) return;

  String? motivo;
  final comentario = TextEditingController();
  final enviar = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModal) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          20 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Reportar respuesta de la IA',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: kColorAzulOscuro,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Cuéntanos qué tiene de malo. Lo revisamos para mejorar.',
              style: TextStyle(color: Color(0xFF5A7080)),
            ),
            const SizedBox(height: 8),
            for (final m in kMotivosReporte)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  motivo == m
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: kColorTurquesa,
                ),
                title: Text(m),
                onTap: () => setModal(() => motivo = m),
              ),
            const SizedBox(height: 6),
            TextField(
              controller: comentario,
              minLines: 1,
              maxLines: 3,
              maxLength: 500,
              decoration: const InputDecoration(
                hintText: 'Comentario (opcional)',
              ),
            ),
            const SizedBox(height: 6),
            ElevatedButton(
              onPressed: motivo == null
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              child: const Text('Enviar reporte'),
            ),
          ],
        ),
      ),
    ),
  );
  final textoComentario = comentario.text.trim();
  comentario.dispose();
  if (enviar != true || motivo == null || !context.mounted) return;

  final mensajero = ScaffoldMessenger.of(context);
  try {
    await Supabase.instance.client.from('reportes_ia').insert({
      'usuario_id': usuario.id,
      'origen': origen,
      'motivo': motivo,
      'comentario': textoComentario,
      'contenido': contenido,
    });
    mensajero.showSnackBar(
      const SnackBar(content: Text('Gracias. Recibimos tu reporte.')),
    );
  } catch (e) {
    debugPrint('[REPORTE] falló: $e');
    mensajero.showSnackBar(
      const SnackBar(
        content: Text('No se pudo enviar el reporte. Intenta de nuevo.'),
      ),
    );
  }
}

/// Archivo que recuerda que la persona aceptó el aviso de audio.
Future<File> _archivoAvisoAudio(String usuarioId) async {
  final base = await getApplicationSupportDirectory();
  final carpeta = Directory('${base.path}/PilotLingoIA/$usuarioId');
  if (!await carpeta.exists()) await carpeta.create(recursive: true);
  return File('${carpeta.path}/aviso_audio_aceptado');
}

/// Antes de la primera escucha muestra el aviso sobre el audio. Devuelve
/// true si la persona ya lo había aceptado o lo acepta ahora.
Future<bool> confirmarAvisoAudio(BuildContext context, String usuarioId) async {
  try {
    final archivo = await _archivoAvisoAudio(usuarioId);
    if (await archivo.exists()) return true;
    if (!context.mounted) return false;

    final acepta = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Uso del micrófono'),
        content: const Text(
          'Pilot Lingo IA graba el audio mientras escucha y lo envía a '
          'Google Gemini para sugerirte respuestas.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Ahora no'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Acepto'),
          ),
        ],
      ),
    );
    if (acepta == true) {
      await archivo.writeAsString(DateTime.now().toIso8601String());
      // Google pide solicitar el permiso justo después del aviso.
      final grabadora = AudioRecorder();
      try {
        await grabadora.hasPermission();
      } finally {
        await grabadora.dispose();
      }
      return true;
    }
    return false;
  } catch (e) {
    debugPrint('[AVISO AUDIO] $e');
    return false;
  }
}

// ============================================================
// MI CUENTA (con Eliminar cuenta, obligatorio en Google Play)
// ============================================================

const String kEliminarCuentaUrl =
    'https://igjpfyvkveljaqqldwii.supabase.co/functions/v1/eliminar-cuenta';

class MiCuentaScreen extends StatefulWidget {
  final Map<String, dynamic>? planData;

  const MiCuentaScreen({super.key, required this.planData});

  @override
  State<MiCuentaScreen> createState() => _MiCuentaScreenState();
}

class _MiCuentaScreenState extends State<MiCuentaScreen> {
  bool _eliminando = false;

  String get _plan =>
      (widget.planData?['plan_actual'] ?? 'free').toString().toLowerCase();

  void _aviso(String texto) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(texto)));
  }

  void _irAlInicio() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _abrir(String url) async {
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok && mounted) _aviso('No se pudo abrir el enlace.');
  }

  Future<void> _cerrarSesion() async {
    await cerrarSesionCompleta();
    if (mounted) _irAlInicio();
  }

  Future<void> _confirmarEliminar() async {
    final tienePago = _plan != 'free';
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar tu cuenta?'),
        content: Text(
          'Se borrarán para siempre tu cuenta, tu plan, tus minutos y los '
          'documentos guardados en este teléfono. No se puede deshacer.'
          '${tienePago ? '\n\nTambién perderás las horas compradas que aún '
                    'no usaste.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar para siempre'),
          ),
        ],
      ),
    );
    if (confirmado == true) await _eliminarCuenta();
  }

  Future<void> _eliminarCuenta() async {
    final sesion = Supabase.instance.client.auth.currentSession;
    if (sesion == null) return _irAlInicio();

    setState(() => _eliminando = true);
    try {
      final r = await http
          .post(
            Uri.parse(kEliminarCuentaUrl),
            headers: {
              'Content-Type': 'application/json',
              'apikey': kSupabasePublishableKey,
              'Authorization': 'Bearer ${sesion.accessToken}',
            },
            body: '{}',
          )
          .timeout(const Duration(seconds: 30));

      if (r.statusCode != 200) {
        debugPrint('[ELIMINAR] ${r.statusCode}: ${r.body}');
        throw Exception('servidor ${r.statusCode}');
      }

      // Documentos guardados solo en este teléfono.
      try {
        final base = await getApplicationSupportDirectory();
        final carpeta = Directory(
          '${base.path}/PilotLingoIA/${sesion.user.id}',
        );
        if (await carpeta.exists()) await carpeta.delete(recursive: true);
      } catch (e) {
        debugPrint('[ELIMINAR] documentos locales: $e');
      }

      await cerrarSesionCompleta();
      if (!mounted) return;
      _aviso('Tu cuenta fue eliminada.');
      _irAlInicio();
    } catch (e) {
      if (!mounted) return;
      setState(() => _eliminando = false);
      _aviso(
        'No se pudo eliminar la cuenta. Revisa tu conexión e intenta de nuevo.',
      );
    }
  }

  Widget _fila(
    IconData icono,
    String texto,
    VoidCallback? alTocar, {
    Color? color,
  }) {
    return ListTile(
      leading: Icon(icono, color: color ?? kColorTurquesaTexto),
      title: Text(
        texto,
        style: TextStyle(
          color: color ?? kColorAzulOscuro,
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: const Icon(Icons.chevron_right, color: Color(0xFF9AB0BC)),
      onTap: _eliminando ? null : alTocar,
    );
  }

  @override
  Widget build(BuildContext context) {
    final usuario = Supabase.instance.client.auth.currentUser;
    final correo = usuario?.email ?? '';
    final esGoogle =
        (usuario?.appMetadata['provider'] ?? '').toString() == 'google';

    return Scaffold(
      appBar: AppBar(title: const Text('Mi cuenta')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Image.asset('assets/logo.png', width: 56, height: 56),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          correo,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: kColorAzulOscuro,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Plan ${nombrePlan(_plan)}'
                          '${esGoogle ? ' · Cuenta de Google' : ''}',
                          style: const TextStyle(color: Color(0xFF5A7080)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                _fila(
                  Icons.workspace_premium_outlined,
                  'Ver planes',
                  () => Navigator.of(context).pop('planes'),
                ),
                _fila(
                  Icons.privacy_tip_outlined,
                  'Política de privacidad',
                  () => _abrir(kUrlPoliticaPrivacidad),
                ),
                _fila(Icons.logout, 'Cerrar sesión', _cerrarSesion),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: _eliminando
                ? const Padding(
                    padding: EdgeInsets.all(18),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        SizedBox(width: 14),
                        Text('Eliminando tu cuenta…'),
                      ],
                    ),
                  )
                : _fila(
                    Icons.delete_forever_outlined,
                    'Eliminar cuenta',
                    _confirmarEliminar,
                    color: Colors.red.shade700,
                  ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// MODELO DE DOCUMENTO LOCAL
// ============================================================

class DocumentoLocal {
  final String id;
  final String nombre;
  final String ruta;
  final String texto;
  final int bytes;
  bool activo;

  // Resumen hecho con IA (planes de pago) y el límite con que se pidió.
  String? resumen;
  int resumenLimite;

  DocumentoLocal({
    required this.id,
    required this.nombre,
    required this.ruta,
    required this.texto,
    required this.bytes,
    this.activo = true,
    this.resumen,
    this.resumenLimite = 0,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'nombre': nombre,
      'ruta': ruta,
      'texto': texto,
      'bytes': bytes,
      'activo': activo,
      if (resumen != null) 'resumen': resumen,
      if (resumen != null) 'resumenLimite': resumenLimite,
    };
  }

  factory DocumentoLocal.fromJson(Map<String, dynamic> json) {
    return DocumentoLocal(
      id: json['id'].toString(),
      nombre: json['nombre'].toString(),
      ruta: json['ruta'].toString(),
      texto: json['texto'].toString(),
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      activo: json['activo'] == true,
      resumen: json['resumen'] as String?,
      resumenLimite: (json['resumenLimite'] as num?)?.toInt() ?? 0,
    );
  }
}

// ============================================================
// PANTALLA DEL COPILOTO
// ============================================================

class CopilotScreen extends StatefulWidget {
  const CopilotScreen({super.key});

  @override
  State<CopilotScreen> createState() => _CopilotScreenState();
}

class _CopilotScreenState extends State<CopilotScreen> {
  final _contextos = const [
    'Entrevista de trabajo',
    'Negociación comercial',
    'Reunión técnica',
    'Llamada de ventas',
    'Conversación general',
  ];

  // null = la persona aún no eligió; se usa "Conversación general".
  String? _contextoElegido;
  String get _contextoSeleccionado =>
      _contextoElegido ?? 'Conversación general';

  final _notasController = TextEditingController();

  Map<String, dynamic>? _planData;
  String? _planError;

  bool _loadingPlan = true;
  bool _loadingDocumentos = true;

  final List<DocumentoLocal> _documentos = [];

  bool _mostrarPanelPlanes = false;

  // Preguntas frecuentes de esta sesión (se preparan una vez).
  List<FaqItem> _faq = [];
  String _faqIdioma = '';
  String? _faqFirma;
  bool _preparandoFaq = false;

  // true mientras se resumen los documentos largos.
  bool _preparandoDocumentos = false;
  bool get _preparando => _preparandoFaq || _preparandoDocumentos;

  // ----------------------------------------------------------
  // INICIALIZACIÓN
  // ----------------------------------------------------------

  @override
  void initState() {
    super.initState();

    _cargarPlanUsuario();
    _cargarDocumentosLocales();
    configurarCompras(_userId);
  }

  @override
  void dispose() {
    _notasController.dispose();
    super.dispose();
  }

  String get _userId => Supabase.instance.client.auth.currentUser?.id ?? '';

  bool get _esPlanPago =>
      (_planData?['plan_actual'] ?? 'free').toString().toLowerCase() != 'free';

  int get _maxDocsPermitidos => _esPlanPago ? kMaxDocsPago : kMaxDocsFree;

  int get _maxBytesDocumento =>
      (_esPlanPago ? kMaxMbPago : kMaxMbFree) * 1024 * 1024;

  int get _cantidadDocumentosActivos =>
      _documentos.where((d) => d.activo).length;

  // ----------------------------------------------------------
  // ALMACENAMIENTO LOCAL PRIVADO
  // ----------------------------------------------------------

  Future<Directory> _directorioUsuario() async {
    final base = await getApplicationSupportDirectory();

    final directorio = Directory('${base.path}/PilotLingoIA/$_userId');

    if (!await directorio.exists()) {
      await directorio.create(recursive: true);
    }

    return directorio;
  }

  Future<Directory> _directorioArchivos() async {
    final base = await _directorioUsuario();

    final directorio = Directory('${base.path}/documentos');

    if (!await directorio.exists()) {
      await directorio.create(recursive: true);
    }

    return directorio;
  }

  Future<File> _archivoIndiceDocumentos() async {
    final directorio = await _directorioUsuario();

    return File('${directorio.path}/documentos.json');
  }

  Future<void> _guardarIndiceDocumentos() async {
    final archivo = await _archivoIndiceDocumentos();

    final contenido = jsonEncode(_documentos.map((d) => d.toJson()).toList());

    await archivo.writeAsString(contenido, flush: true);
  }

  Future<void> _cargarDocumentosLocales() async {
    if (_userId.isEmpty) {
      if (mounted) {
        setState(() => _loadingDocumentos = false);
      }
      return;
    }

    try {
      final archivo = await _archivoIndiceDocumentos();

      if (await archivo.exists()) {
        final contenido = await archivo.readAsString();
        final decoded = jsonDecode(contenido);

        if (decoded is List) {
          final documentosCargados = <DocumentoLocal>[];

          for (final item in decoded) {
            if (item is! Map) continue;

            final documento = DocumentoLocal.fromJson(
              Map<String, dynamic>.from(item),
            );

            if (await File(documento.ruta).exists()) {
              documentosCargados.add(documento);
            }
          }

          if (!mounted) return;

          setState(() {
            _documentos
              ..clear()
              ..addAll(documentosCargados);
          });

          await _guardarIndiceDocumentos();
        }
      }
    } catch (e) {
      debugPrint('Error cargando documentos locales: $e');
    } finally {
      if (mounted) {
        setState(() => _loadingDocumentos = false);
      }
    }
  }

  // ----------------------------------------------------------
  // EXTRACCIÓN DE TEXTO
  // ----------------------------------------------------------

  String _limpiarTexto(String texto) {
    return texto
        .replaceAll('\u0000', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  Future<String> _extraerTexto(String extension, Uint8List bytes) async {
    switch (extension.toLowerCase()) {
      case 'txt':
      case 'md':
        return _limpiarTexto(utf8.decode(bytes, allowMalformed: true));

      case 'pdf':
        final documentoPdf = PdfDocument(inputBytes: bytes);

        try {
          final texto = PdfTextExtractor(documentoPdf).extractText();

          return _limpiarTexto(texto);
        } finally {
          documentoPdf.dispose();
        }

      case 'docx':
        return _extraerTextoDocx(bytes);

      default:
        throw Exception('Formato de documento no compatible.');
    }
  }

  String _extraerTextoDocx(Uint8List bytes) {
    final archivoZip = ZipDecoder().decodeBytes(bytes);

    final archivosXml = archivoZip.files.where(
      (archivo) => archivo.name == 'word/document.xml',
    );

    if (archivosXml.isEmpty) {
      throw Exception('No se encontró el contenido del documento Word.');
    }

    final contenido = archivosXml.first.content;

    final xmlTexto = utf8.decode(contenido as List<int>, allowMalformed: true);

    final xml = XmlDocument.parse(xmlTexto);

    final parrafos = <String>[];

    for (final parrafo in xml.findAllElements('w:p')) {
      final fragmentos = <String>[];

      for (final elemento in parrafo.descendants.whereType<XmlElement>()) {
        if (elemento.name.local == 't') {
          fragmentos.add(elemento.innerText);
        }
      }

      final textoParrafo = fragmentos.join().trim();

      if (textoParrafo.isNotEmpty) {
        parrafos.add(textoParrafo);
      }
    }

    return _limpiarTexto(parrafos.join('\n'));
  }

  // ----------------------------------------------------------
  // ADJUNTAR DOCUMENTOS
  // ----------------------------------------------------------

  Future<void> _adjuntarDocumentoLocal() async {
    if (_loadingDocumentos || _loadingPlan) {
      return;
    }

    if (_userId.isEmpty) return;

    if (_documentos.length >= _maxDocsPermitidos) {
      _mostrarMensaje(
        _esPlanPago ? 'Tu plan permite conservar hasta $kMaxDocsPago documentos.' : 'El plan Free permite conservar 1 documento. Elimina el actual para agregar otro.',
      );
      return;
    }

    try {
      // API compatible con file_picker 13.
      final archivo = await fp.FilePicker.pickFile(
        type: fp.FileType.custom,
        allowedExtensions: ['txt', 'md', 'pdf', 'docx'],
      );

      if (archivo == null) return;

      // Leer el tamaño usando la API actual.
      final int? tamanoConocido = archivo.lengthSync();
      final int tamano = tamanoConocido ?? (await archivo.length() ?? 0);

      if (tamano <= 0) {
        _mostrarMensaje('No se pudo determinar el tamaño del archivo.');
        return;
      }

      if (tamano > _maxBytesDocumento) {
        _mostrarMensaje(
          'El archivo supera el límite de ${_esPlanPago ? 15 : 5} MB de tu plan.',
        );
        return;
      }

      final extension = archivo.extension?.toLowerCase() ?? '';

      if (!['txt', 'md', 'pdf', 'docx'].contains(extension)) {
        _mostrarMensaje('Formato de archivo no permitido.');
        return;
      }

      final Uint8List bytes = await archivo.readAsBytes();

      if (bytes.isEmpty) {
        _mostrarMensaje('No se pudo leer el archivo seleccionado.');
        return;
      }

      if (bytes.length > _maxBytesDocumento) {
        _mostrarMensaje('El archivo supera el límite permitido.');
        return;
      }

      _mostrarMensaje('Extrayendo texto del documento...');

      final textoExtraido = await _extraerTexto(extension, bytes);

      if (textoExtraido.trim().isEmpty) {
        _mostrarMensaje(
          extension == 'pdf'
              ? 'No se encontró texto legible. Si el PDF es un escaneo de imágenes, necesita OCR.'
              : 'No se encontró texto legible en el documento.',
        );
        return;
      }

      final directorio = await _directorioArchivos();

      final id = DateTime.now().microsecondsSinceEpoch.toString();

      final nombreSeguro = archivo.name.replaceAll(
        RegExp(r'[^a-zA-Z0-9._-]'),
        '_',
      );

      final nombreFinal = nombreSeguro.isEmpty
          ? 'documento.$extension'
          : nombreSeguro;

      final ruta = '${directorio.path}/$id-$nombreFinal';

      final archivoLocal = File(ruta);

      await archivoLocal.writeAsBytes(bytes, flush: true);

      final documento = DocumentoLocal(
        id: id,
        nombre: archivo.name,
        ruta: ruta,
        texto: textoExtraido,
        bytes: bytes.length,
        activo: true,
      );

      if (!mounted) return;

      setState(() {
        _documentos.add(documento);
      });

      await _guardarIndiceDocumentos();

      _mostrarMensaje('Documento guardado en el teléfono correctamente.');
    } catch (e) {
      _mostrarMensaje('Error al adjuntar documento: $e');
    }
  }

  // ----------------------------------------------------------
  // ACTIVAR / DESACTIVAR DOCUMENTOS
  // ----------------------------------------------------------

  Future<void> _cambiarEstadoDocumento(
    DocumentoLocal documento,
    bool activo,
  ) async {
    if (activo && !documento.activo) {
      if (_cantidadDocumentosActivos >= _maxDocsPermitidos) {
        _mostrarMensaje(
          'Tu plan permite activar hasta $_maxDocsPermitidos documentos.',
        );
        return;
      }
    }

    setState(() {
      documento.activo = activo;
    });

    await _guardarIndiceDocumentos();
  }

  // ----------------------------------------------------------
  // ELIMINAR DOCUMENTOS
  // ----------------------------------------------------------

  Future<void> _eliminarDocumento(DocumentoLocal documento) async {
    try {
      final archivo = File(documento.ruta);

      if (await archivo.exists()) {
        await archivo.delete();
      }

      if (!mounted) return;

      setState(() {
        _documentos.removeWhere((d) => d.id == documento.id);
      });

      await _guardarIndiceDocumentos();

      _mostrarMensaje('Documento eliminado del almacenamiento local.');
    } catch (e) {
      _mostrarMensaje('No se pudo eliminar el documento: $e');
    }
  }

  // ----------------------------------------------------------
  // COMPACTACIÓN LOCAL DE DOCUMENTOS
  // ----------------------------------------------------------

  /// Texto de los documentos activos que se envía en cada consulta.
  String _construirDocumentosContexto() {
    final activos = _documentos.where((d) => d.activo).toList();
    if (!_esPlanPago) {
      return _recortarPorLineas(activos, kMaxCaracteresDocumentos);
    }

    // Planes de pago: cada documento tiene su propio espacio y va completo,
    // resumido o, si el resumen no se pudo hacer, recortado.
    final espacios = _espaciosDe(activos);
    return [
      for (var i = 0; i < activos.length; i++)
        if (_textoListo(activos[i], espacios[i]) case final texto?)
          '${encabezadoDocumento(activos[i].nombre)}$texto'
        else
          _recortarPorLineas([activos[i]], espacios[i]),
    ].join('\n\n');
  }

  List<int> _espaciosDe(List<DocumentoLocal> documentos) =>
      repartirEspacio([for (final d in documentos) d.texto.length]);

  /// El texto completo si cabe, o su resumen si sirve para ese espacio.
  /// null si hay que resumirlo.
  String? _textoListo(DocumentoLocal documento, int espacio) {
    if (documento.texto.length <= espacio) return documento.texto;
    return resumenSirve(documento.resumen, documento.resumenLimite, espacio)
        ? documento.resumen
        : null;
  }

  /// Resume una sola vez los documentos largos (planes de pago) y guarda el
  /// resumen en el teléfono. Si algo falla, se sigue con el texto recortado.
  Future<void> _prepararDocumentos() async {
    if (!_esPlanPago || _preparandoDocumentos) return;

    final activos = _documentos.where((d) => d.activo).toList();
    final espacios = _espaciosDe(activos);
    final pendientes = [
      for (var i = 0; i < activos.length; i++)
        if (_textoListo(activos[i], espacios[i]) == null)
          (documento: activos[i], espacio: espacios[i]),
    ];
    if (pendientes.isEmpty) return;

    FocusScope.of(context).unfocus();
    setState(() => _preparandoDocumentos = true);

    final resultados = await Future.wait([
      for (final p in pendientes)
        solicitarResumenDocumento(
          nombre: p.documento.nombre,
          texto: p.documento.texto,
          limite: p.espacio,
        ),
    ]);

    var fallidos = 0;
    for (var i = 0; i < pendientes.length; i++) {
      final resumen = resultados[i];
      if (resumen == null) {
        fallidos++;
        continue;
      }
      pendientes[i].documento
        ..resumen = resumen
        ..resumenLimite = pendientes[i].espacio;
    }

    if (!mounted) return;
    setState(() => _preparandoDocumentos = false);
    if (fallidos > 0) {
      _mostrarMensaje(
        '${fallidos == 1 ? 'No se pudo resumir un documento' : 'No se pudieron resumir $fallidos documentos'}. '
        'Por ahora se usará una parte de su texto.',
      );
    }
    if (fallidos < pendientes.length) {
      try {
        await _guardarIndiceDocumentos();
      } catch (e) {
        debugPrint('No se pudo guardar el resumen: $e');
      }
    }
  }

  /// Elige las líneas más útiles (títulos, viñetas e inicio) hasta el límite.
  String _recortarPorLineas(List<DocumentoLocal> activos, int limite) {
    if (activos.isEmpty) return '';

    final candidatos = <Map<String, dynamic>>[];
    final lineasUnicas = <String>{};

    int orden = 0;

    for (final documento in activos) {
      final lineas = documento.texto
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();

      for (final lineaOriginal in lineas) {
        final linea = lineaOriginal.replaceAll(RegExp(r'\s+'), ' ');

        if (linea.length < 3) continue;

        // Evitar repetir exactamente la misma línea.
        final clave = linea.toLowerCase();

        if (!lineasUnicas.add(clave)) continue;

        int prioridad = 1;

        final esTitulo =
            linea.length <= 100 &&
            (linea == linea.toUpperCase() ||
                RegExp(
                  r'^(resumen|objetivo|experiencia|resultados|conclusiones|perfil|responsabilidades|requisitos|summary|experience|skills|results|conclusion|objective)\b',
                  caseSensitive: false,
                ).hasMatch(linea));

        final esVineta = RegExp(r'^[-•*▪◦]|\d+[.)]\s').hasMatch(linea);

        if (esTitulo) prioridad = 4;
        if (esVineta) prioridad = 3;

        if (orden < 3 && prioridad < 3) {
          prioridad = 2;
        }

        candidatos.add({
          'orden': orden,
          'prioridad': prioridad,
          'texto': linea,
          'documento': documento.nombre,
        });

        orden++;
      }
    }

    if (candidatos.isEmpty) return '';

    // Priorizar títulos, viñetas y contenido inicial.
    candidatos.sort((a, b) {
      final comparacion = (b['prioridad'] as int).compareTo(
        a['prioridad'] as int,
      );

      if (comparacion != 0) return comparacion;

      return (a['orden'] as int).compareTo(b['orden'] as int);
    });

    final seleccionados = <Map<String, dynamic>>[];

    int caracteresUsados = 0;

    for (final candidato in candidatos) {
      final nombre = candidato['documento'] as String;
      final texto = candidato['texto'] as String;

      final bloque = '[$nombre] $texto';
      final costo = bloque.length + (seleccionados.isEmpty ? 0 : 1);

      if (caracteresUsados + costo <= limite) {
        seleccionados.add(candidato);
        caracteresUsados += costo;
        continue;
      }

      // Aprovechar el espacio restante con un truncamiento
      // que procure terminar en una palabra completa.
      final disponible =
          limite -
          caracteresUsados -
          (seleccionados.isEmpty ? 0 : 1);

      if (disponible >= 20) {
        final prefijo = bloque.substring(0, disponible);

        final ultimoEspacio = prefijo.lastIndexOf(' ');

        final fragmento = ultimoEspacio > 10
            ? prefijo.substring(0, ultimoEspacio)
            : prefijo;

        if (fragmento.isNotEmpty) {
          seleccionados.add({...candidato, 'textoCompactado': fragmento});
        }
      }

      break;
    }

    // Recuperar el orden original de lectura.
    seleccionados.sort(
      (a, b) => (a['orden'] as int).compareTo(b['orden'] as int),
    );

    final resultado = seleccionados
        .map((candidato) {
          final texto =
              candidato['textoCompactado'] ??
              '[${candidato['documento']}] ${candidato['texto']}';

          if (candidato['textoCompactado'] != null) {
            return texto;
          }

          return '[${candidato['documento']}] ${candidato['texto']}';
        })
        .join('\n');

    if (resultado.length <= limite) {
      return resultado;
    }

    return resultado.substring(0, limite);
  }

  // ----------------------------------------------------------
  // MENSAJES
  // ----------------------------------------------------------

  void _mostrarMensaje(String mensaje) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(mensaje), duration: const Duration(seconds: 3)),
    );
  }

  // ----------------------------------------------------------
  // PLAN DEL USUARIO
  // ----------------------------------------------------------

  Future<void> _cargarPlanUsuario({bool sincronizado = false}) async {
    if (!mounted) return;

    if (_userId.isEmpty) {
      setState(() {
        _loadingPlan = false;
        _planError = 'No se encontró un usuario autenticado.';
      });
      return;
    }

    setState(() {
      _loadingPlan = true;
      _planError = null;
    });

    try {
      final supabase = Supabase.instance.client;

      final data = await supabase
          .from('usuarios_planes')
          .select()
          .eq('usuario_id', _userId)
          .maybeSingle();

      // El plan lo crea el trigger on_auth_user_created al registrarse.
      // La app solo lo lee; no puede crearlo ni modificarlo.
      if (!mounted) return;

      // Si un plan pagado de la tienda aparece vencido, puede que Google
      // ya lo haya renovado: se sincroniza una vez y se vuelve a leer.
      final vence = DateTime.tryParse(
        (data?['fecha_vencimiento'] ?? '').toString(),
      );
      final deTienda = (data?['suscripcion_producto'] ?? '')
          .toString()
          .isNotEmpty;
      if (!sincronizado &&
          deTienda &&
          vence != null &&
          vence.isBefore(DateTime.now())) {
        await sincronizarPlanServidor();
        if (!mounted) return;
        await _cargarPlanUsuario(sincronizado: true);
        return;
      }

      setState(() {
        _planData = data;
        _planError = data == null
            ? 'No se encontró tu plan. Cierra sesión y vuelve a entrar; '
                  'si continúa, contacta a soporte.'
            : null;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _planData = null;
        _planError = 'No se pudo cargar el plan: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _loadingPlan = false);
      }
    }
  }

  // ----------------------------------------------------------
  // TEXTO DE SALDO Y PLAN EN LA PANTALLA DE CONFIGURACIÓN
  // ----------------------------------------------------------

  // ----------------------------------------------------------
  // ABRIR COPILOTO EN VIVO
  // ----------------------------------------------------------

  Future<void> _abrirCopilotoEnVivo() async {
    if (_loadingPlan || _loadingDocumentos || _planData == null) {
      _mostrarMensaje('Espera a que se carguen tu plan y tus documentos.');
      return;
    }

    // Aviso del micrófono (solo la primera vez) antes de abrir el en vivo.
    final usuarioId = Supabase.instance.client.auth.currentUser?.id ?? '';
    if (!await confirmarAvisoAudio(context, usuarioId)) return;
    if (!mounted) return;

    final planActual = (_planData?['plan_actual'] ?? 'free')
        .toString()
        .toLowerCase();

    // _prepararFaq ya prepara los documentos cuando hace falta llamarla.
    if (_faqAlDia) await _prepararDocumentos();
    if (!mounted) return;

    // Si no se tocó "enviar" ni "Ensayo rápido", las preguntas
    // frecuentes se preparan ahora. Si fallan, se sigue sin ellas.
    if (!_faqAlDia) {
      final ok = await _prepararFaq(avisar: false);
      if (!ok) {
        _mostrarMensaje(
          'No se pudieron preparar las preguntas frecuentes. '
          'El copiloto funcionará igual.',
        );
      }
    }
    if (!mounted) return;

    final resultado = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => LiveCopilotScreen(
          contexto: _contextoSeleccionado,
          notas: _notasController.text.trim(),
          documentosContexto: _construirDocumentosContexto(),
          esPlanFree: planActual == 'free',
          faq: _faqAlDia ? _faq : const [],
        ),
      ),
    );

    if (!mounted) return;

    await _cargarPlanUsuario();

    if (resultado == true && mounted) {
      setState(() => _mostrarPanelPlanes = true);
    }
  }

  // ----------------------------------------------------------
  // PANEL DE PLANES
  // ----------------------------------------------------------

  Future<void> _abrirMiCuenta() async {
    final opcion = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => MiCuentaScreen(planData: _planData)),
    );
    if (opcion == 'planes' && mounted) await _abrirPlanes();
  }

  Future<void> _abrirPlanes() async {
    final cambio = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => PlanesScreen(planData: _planData)),
    );
    if (!mounted) return;
    if (cambio == true) setState(() => _mostrarPanelPlanes = false);
    await _cargarPlanUsuario();
  }

  Widget _buildPanelPlanes() {
    return Card(
      color: Colors.amber.shade50,
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Límite alcanzado o sin saldo disponible',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            const Text('Elige un plan para seguir usando el copiloto.'),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _abrirPlanes,
              icon: const Icon(Icons.workspace_premium),
              label: const Text('Ver planes'),
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  _mostrarPanelPlanes = false;
                });
              },
              child: const Text('Cerrar panel'),
            ),
          ],
        ),
      ),
    );
  }

  // ----------------------------------------------------------
  // PANEL DE DOCUMENTOS
  // ----------------------------------------------------------

  // ----------------------------------------------------------
  // PREGUNTAS FRECUENTES DE LA SESIÓN
  // ----------------------------------------------------------

  // Identifica con qué contexto, notas y documentos se prepararon.
  // De los documentos basta su id: el texto de cada uno nunca cambia.
  String _firmaActual() => [
    _contextoSeleccionado,
    _notasController.text.trim(),
    _esPlanPago,
    for (final d in _documentos)
      if (d.activo) d.id,
  ].join('\u0001');

  bool get _faqAlDia => _faq.isNotEmpty && _faqFirma == _firmaActual();

  Future<bool> _prepararFaq({bool avisar = true}) async {
    if (_preparando) return false;
    FocusScope.of(context).unfocus();
    await _prepararDocumentos();
    if (!mounted) return false;
    setState(() => _preparandoFaq = true);

    final firma = _firmaActual();
    final faq = await solicitarPreguntasFrecuentes(
      contexto: _contextoSeleccionado,
      notas: _notasController.text.trim(),
      documentos: _construirDocumentosContexto(),
    );

    if (!mounted) return false;
    final ok = faq != null && faq.preguntas.isNotEmpty;
    setState(() {
      _preparandoFaq = false;
      if (ok) {
        _faq = faq.preguntas;
        _faqIdioma = faq.idioma;
        _faqFirma = firma;
      }
    });

    if (avisar) {
      _mostrarMensaje(
        ok
            ? 'Listo: ${faq.preguntas.length} preguntas preparadas. Revísalas en Ensayo rápido.'
            : 'No se pudieron preparar las preguntas. Intenta de nuevo.',
      );
    }
    return ok;
  }

  Future<void> _abrirEnsayoRapido() async {
    if (_faqAlDia) await _prepararDocumentos();
    if (!mounted) return;
    if (!_faqAlDia) {
      final ok = await _prepararFaq(avisar: false);
      if (!ok) {
        _mostrarMensaje(
          'No se pudieron preparar las preguntas. Intenta de nuevo.',
        );
        return;
      }
    }
    if (!mounted) return;
    final editadas = await Navigator.of(context).push<List<FaqItem>>(
      MaterialPageRoute(
        builder: (_) => EnsayoRapidoScreen(
          faq: _faq,
          idioma: _faqIdioma,
          contexto: _contextoSeleccionado,
          notas: _notasController.text.trim(),
          documentos: _construirDocumentosContexto(),
        ),
      ),
    );
    if (editadas != null && mounted) {
      setState(() => _faq = editadas);
    }
  }

  Future<void> _cerrarSesion() async {
    await cerrarSesionCompleta();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  // ----------------------------------------------------------
  // PANTALLA PREVIA (MODO CLARO)
  // ----------------------------------------------------------

  Widget _encabezado() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset('assets/logo.png', width: 64, height: 64),
              const SizedBox(height: 2),
              const Text.rich(
                TextSpan(
                  text: 'Pilot Lingo ',
                  children: [
                    TextSpan(
                      text: 'IA',
                      style: TextStyle(color: kColorTurquesa),
                    ),
                  ],
                ),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: kColorAzulOscuro,
                ),
              ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(child: _tarjetaPlan()),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            tooltip: 'Mi cuenta',
            onSelected: (opcion) {
              if (opcion == 'cuenta') _abrirMiCuenta();
              if (opcion == 'planes') _abrirPlanes();
              if (opcion == 'salir') _cerrarSesion();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'cuenta', child: Text('Mi cuenta')),
              PopupMenuItem(value: 'planes', child: Text('Ver planes')),
              PopupMenuItem(value: 'salir', child: Text('Cerrar sesión')),
            ],
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFD5E3E9)),
              ),
              child: const Icon(Icons.person_outline, color: kColorAzulOscuro),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tarjetaPlan() {
    String etiqueta = 'PLAN';
    String detalle = 'Cargando saldo...';
    double progreso = 0;

    if (_planError != null) {
      detalle = _planError!;
    } else if (!_loadingPlan && _planData != null) {
      final plan = (_planData!['plan_actual'] ?? 'free')
          .toString()
          .toLowerCase();
      etiqueta = 'PLAN ${nombrePlan(plan).toUpperCase()}';
      if (plan == 'free') {
        final s = (_planData!['sesiones_free_restantes'] as num?)?.toInt() ?? 0;
        detalle =
            '$s de $kSesionesFree sesiones · $kMinutosSesionFree min c/u';
        progreso = (s / kSesionesFree).clamp(0.0, 1.0);
      } else {
        final total =
            (_planData!['minutos_bolsa_totales'] as num?)?.toDouble() ?? 0.0;
        final usados =
            (_planData!['minutos_consumidos'] as num?)?.toDouble() ?? 0.0;
        final resta = (total - usados).clamp(0.0, total);
        detalle =
            '${(resta / 60).toStringAsFixed(1)} de ${(total / 60).toStringAsFixed(0)} horas';
        progreso = total == 0 ? 0 : (resta / total).clamp(0.0, 1.0);
      }
    }

    return Material(
      color: Colors.white,
      elevation: 2,
      shadowColor: const Color(0x22163343),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _loadingPlan ? null : _abrirPlanes,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Recuadro gris con el plan: ocupa todo el ancho para que
              // el nombre se vea completo (p. ej. "PLAN SUPER PREMIUM").
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF0F3),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  etiqueta,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF4B6575),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                detalle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: kColorAzulOscuro,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: _loadingPlan ? null : progreso,
                        minHeight: 6,
                        color: const Color(0xFF3DB24A),
                        backgroundColor: const Color(0xFFE3ECF0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'Ver planes ›',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF3F7A0E),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _decoracionCampo({String? pista}) {
    final borde = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Color(0xFFD5E3E9)),
    );
    return InputDecoration(
      hintText: pista,
      hintStyle: const TextStyle(color: Color(0xFF5A7080), height: 1.4),
      filled: true,
      fillColor: const Color(0xFFF8FBFC),
      border: borde,
      enabledBorder: borde,
      focusedBorder: borde.copyWith(
        borderSide: const BorderSide(color: kColorTurquesa, width: 1.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    );
  }

  Widget _buildPanelDocumentos() {
    if (_loadingDocumentos) return const LinearProgressIndicator();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final documento in _documentos)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.only(left: 4),
            decoration: BoxDecoration(
              color: documento.activo
                  ? const Color(0xFFEAF7FA)
                  : const Color(0xFFF1F4F6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Checkbox(
                  value: documento.activo,
                  activeColor: kColorTurquesa,
                  onChanged: _preparando
                      ? null
                      : (valor) => _cambiarEstadoDocumento(
                          documento,
                          valor ?? false,
                        ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        documento.nombre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: kColorAzulOscuro,
                        ),
                      ),
                      Text(
                        documento.activo
                            ? 'Activo'
                            : 'Guardado · no se enviará',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: documento.activo
                              ? kColorTurquesaTexto
                              : const Color(0xFF6B7C86),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Eliminar documento',
                  icon: const Icon(
                    Icons.delete_outline,
                    color: Color(0xFFC0392B),
                  ),
                  onPressed: _preparando
                      ? null
                      : () => _eliminarDocumento(documento),
                ),
              ],
            ),
          ),
        OutlinedButton(
          onPressed: (_loadingDocumentos || _loadingPlan || _preparando)
              ? null
              : _adjuntarDocumentoLocal,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(44),
            foregroundColor: kColorTurquesaTexto,
            side: const BorderSide(color: Color(0xFF9CC9D4)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: const Text(
            '+ Adjuntar documento',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        if (_preparandoDocumentos) ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          const Text(
            'Resumiendo tus documentos… Solo se hace una vez.',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: kColorTurquesaTexto,
            ),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          'TXT, MD, PDF o DOCX · máximo ${_esPlanPago ? 15 : 5} MB. '
          'Se guardan solo en tu teléfono.'
          '${_esPlanPago ? ' Los largos se resumen con IA antes de empezar.' : ''}',
          style: const TextStyle(fontSize: 11.5, color: Color(0xFF5A7080)),
        ),
      ],
    );
  }

  Widget _campoNotas() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            TextField(
              controller: _notasController,
              minLines: 4,
              maxLines: 7,
              keyboardType: TextInputType.multiline,
              onChanged: (_) => setState(() {}),
              decoration:
                  _decoracionCampo(
                    pista:
                        'NOTAS: Coloca el idioma, motivos y otros puntos '
                        'claves de la conversación',
                  ).copyWith(
                    contentPadding: const EdgeInsets.fromLTRB(14, 12, 60, 12),
                  ),
            ),
            Positioned(
              right: 8,
              bottom: 8,
              child: Material(
                color: kColorTurquesa,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _preparando ? null : () => _prepararFaq(),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: _preparando
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.arrow_forward,
                              color: Colors.white,
                              semanticLabel:
                                  'Enviar notas y preparar preguntas',
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_preparandoFaq || _faqAlDia) ...[
          const SizedBox(height: 8),
          Text(
            _preparandoFaq
                ? 'Preparando 10 preguntas frecuentes…'
                : '✓ ${_faq.length} preguntas listas para esta sesión',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: kColorTurquesaTexto,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cargando = _loadingPlan || _loadingDocumentos || _planData == null;

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            _encabezado(),
            Expanded(
              child: Container(
                decoration: const BoxDecoration(
                  color: kColorFondoClaro,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
                  children: [
                    // Contexto, documentos y notas en un solo bloque.
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: kColorBorde),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: _contextoElegido,
                            isExpanded: true,
                            iconSize: 44,
                            hint: const Text(
                              'ELEGIR CONTEXTO',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.3,
                                color: Color(0xFF4B6575),
                              ),
                            ),
                            icon: const Icon(
                              Icons.arrow_drop_down,
                              color: kColorTurquesa,
                            ),
                            decoration: _decoracionCampo().copyWith(
                              contentPadding: const EdgeInsets.fromLTRB(
                                14,
                                6,
                                4,
                                6,
                              ),
                            ),
                            items: _contextos
                                .map(
                                  (c) => DropdownMenuItem(
                                    value: c,
                                    child: Text(c),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(() => _contextoElegido = val);
                              }
                            },
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'DOCUMENTOS',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.3,
                                    color: Color(0xFF4B6575),
                                  ),
                                ),
                              ),
                              Text(
                                '${_documentos.length}/$_maxDocsPermitidos',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF4B6575),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _buildPanelDocumentos(),
                          const SizedBox(height: 16),
                          _campoNotas(),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: 54,
                      child: OutlinedButton.icon(
                        onPressed: (cargando || _preparando)
                            ? null
                            : _abrirEnsayoRapido,
                        icon: const Icon(Icons.mic_none),
                        label: const Text(
                          'Ensayo rápido',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: kColorTurquesaTexto,
                          side: const BorderSide(
                            color: kColorTurquesa,
                            width: 2,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    BotonPrincipalVerde(
                      texto: 'Abrir copiloto en vivo',
                      icono: Icons.headset_mic_outlined,
                      onPressed: (cargando || _preparando)
                          ? null
                          : _abrirCopilotoEnVivo,
                    ),
                    if (_mostrarPanelPlanes) _buildPanelPlanes(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// COPILOTO EN VIVO (MODO OSCURO + ESCUCHA AUTOMÁTICA)
// ============================================================

class LiveCopilotScreen extends StatefulWidget {
  final String contexto;
  final String notas;
  final String documentosContexto;
  final bool esPlanFree;
  final List<FaqItem> faq;

  const LiveCopilotScreen({
    super.key,
    required this.contexto,
    required this.notas,
    required this.documentosContexto,
    required this.esPlanFree,
    this.faq = const [],
  });

  @override
  State<LiveCopilotScreen> createState() => _LiveCopilotScreenState();
}

class _FragmentoAudio {
  final String ruta;
  final double segundosAudio;
  final int segundosSesion;
  final bool contieneVoz;

  const _FragmentoAudio({
    required this.ruta,
    required this.segundosAudio,
    required this.segundosSesion,
    required this.contieneVoz,
  });
}

class _LiveCopilotScreenState extends State<LiveCopilotScreen>
    with SingleTickerProviderStateMixin {
  // Detección de voz adaptable al ruido del lugar (valores en dBFS, que
  // son negativos). La app mide el ruido de fondo y considera voz solo lo
  // que lo supera con claridad; la intervención termina cuando el volumen
  // baja bastante respecto del pico de esa voz, aunque siga el ruido.
  static const double _margenInicioVozDb = 12.0;
  static const double _margenContinuidadVozDb = 7.0;
  static const double _caidaDesdePicoDb = 15.0;
  static const double _umbralInicioMinimoDbfs = -42.0;
  static const double _umbralInicioMaximoDbfs = -18.0;
  double? _ruidoFondoDbfs;
  double _picoVozDbfs = -160.0;
  // true cuando la persona tocó "Forzar respuesta".
  bool _envioForzado = false;
  static const int _silencioParaEnviarMs = 1400;
  static const int _duracionMinimaVozMs = 650;
  static const int _duracionMaximaFragmentoSeg = 39;
  static const int _duracionMaximaFreeSeg = kMinutosSesionFree * 60;

  AudioRecorder? _recorder;
  StreamSubscription<Amplitude>? _amplitudeSubscription;
  Timer? _relojSesion;
  final Stopwatch _cronometroSesion = Stopwatch();
  final Queue<_FragmentoAudio> _colaAudio = Queue<_FragmentoAudio>();

  DateTime? _inicioFragmento;
  DateTime? _inicioVoz;
  DateTime? _ultimaVoz;

  bool _escuchando = false;
  bool _rotandoFragmento = false;
  bool _procesandoCola = false;
  bool _sesionServidorActiva = false;
  bool _finalizando = false;
  bool _limiteAlcanzado = false;
  bool _vozActiva = false;
  bool _analizando = false;
  int _muestrasVoz = 0;

  int _segundosSesion = 0;
  String _estado = 'Listo para escuchar';
  String _idiomaDetectado = '';
  String _resumenInterlocutor = '';
  String _estrategia = '';
  // true cuando lo que se ve es una respuesta guardada (sin Gemini).
  bool _respuestaLocal = false;
  List<Map<String, String>> _lineasBilingues = [];
  // true mientras se espera el idioma de la intervención en curso.
  bool _identificandoIdioma = false;
  // Idioma de la conversación: se detecta una sola vez por sesión.
  String _idiomaSesion = '';

  // Animación de pulso para el indicador de estado.
  late final AnimationController _pulso = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  Future<void>? _procesoRotacion;
  Future<void>? _procesoCola;

  String get _userId => Supabase.instance.client.auth.currentUser?.id ?? '';

  @override
  void dispose() {
    // Respaldo por si la pantalla se cierra sin pasar por "Detener".
    _finalizarSesionServidor();
    _relojSesion?.cancel();
    _amplitudeSubscription?.cancel();
    final recorder = _recorder;
    if (recorder != null) {
      recorder.dispose();
    }
    _cronometroSesion.stop();
    _pulso.dispose();
    super.dispose();
  }

  // ----------------------------------------------------------
  // SESIÓN EN EL SERVIDOR
  // El servidor registra el inicio y el fin de la sesión y cobra
  // el tiempo total (reloj). La app solo avisa cuándo empieza y
  // cuándo termina.
  // ----------------------------------------------------------

  Future<Map<String, dynamic>> _llamarAccionSesion(String accion) async {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    if (token == null) {
      throw Exception('La sesión de usuario ha expirado.');
    }

    final response = await http
        .post(
          Uri.parse(kProcesarAudioUrl),
          headers: {
            'Content-Type': 'application/json',
            'apikey': kSupabasePublishableKey,
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'accion': accion, 'usuario_id': _userId}),
        )
        .timeout(const Duration(seconds: 20));

    dynamic decoded;
    try {
      decoded = response.body.isNotEmpty ? jsonDecode(response.body) : {};
    } catch (_) {
      decoded = {};
    }
    final body = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};

    if (response.statusCode != 200) {
      throw Exception(
        'HTTP ${response.statusCode}: ${body['error'] ?? response.body}',
      );
    }
    return body;
  }

  String _mensajeCodigo(String codigo) {
    switch (codigo) {
      case 'SIN_SALDO':
        return 'Saldo agotado. Vuelve a configuración.';
      case 'PLAN_VENCIDO':
        return 'Tu plan venció. Vuelve a configuración.';
      case 'LIMITE_SESION_FREE_20MIN':
        return 'Sesión gratuita finalizada. Vuelve a configuración.';
      case 'SIN_SESION':
        return 'La sesión se cerró en el servidor. Vuelve a configuración.';
      case 'PLAN_NO_ENCONTRADO':
        return 'No se encontró tu plan. Vuelve a configuración.';
      default:
        return 'No se pudo continuar la sesión ($codigo).';
    }
  }

  Future<void> _finalizarSesionServidor() async {
    if (!_sesionServidorActiva) return;
    _sesionServidorActiva = false;
    try {
      await _llamarAccionSesion('finalizar_sesion');
    } catch (e) {
      // Si falla, el tiempo ya cobrado queda registrado y la próxima
      // sesión reemplaza a esta sin cobrar de más.
      debugPrint('No se pudo cerrar la sesión en el servidor: $e');
    }
  }

  Future<void> _iniciarEscucha() async {
    if (_escuchando || _finalizando) return;
    if (_userId.isEmpty) {
      _mostrarMensaje('No hay una sesión de usuario autenticada.');
      return;
    }

    // Aviso obligatorio sobre el audio (solo la primera vez).
    if (!await confirmarAvisoAudio(context, _userId)) return;
    if (!mounted) return;

    // Registrar el inicio en el servidor antes de abrir el micrófono.
    // Aquí se descuenta la sesión Free o se valida el saldo pagado.
    if (mounted) setState(() => _estado = 'Iniciando sesión...');
    try {
      final inicio = await _llamarAccionSesion('iniciar_sesion');
      final codigo = (inicio['codigo'] ?? '').toString();
      if (codigo != 'OK') {
        if (mounted) {
          setState(() {
            _limiteAlcanzado = true;
            _estado = _mensajeCodigo(codigo);
          });
        }
        return;
      }
      _sesionServidorActiva = true;
    } catch (e) {
      if (mounted) setState(() => _estado = 'No se pudo iniciar la sesión');
      _mostrarMensaje('No se pudo iniciar la sesión: $e');
      return;
    }

    final recorder = AudioRecorder();
    _recorder = recorder;
    try {
      final permiso = await recorder.hasPermission();
      if (!permiso) {
        _mostrarMensaje('Debes conceder permiso para usar el micrófono.');
        await recorder.dispose();
        _recorder = null;
        await _finalizarSesionServidor();
        if (mounted) setState(() => _estado = 'Listo para escuchar');
        return;
      }

      if (!mounted) return;
      setState(() {
        _escuchando = true;
        _limiteAlcanzado = false;
        _finalizando = false;
        _estado = 'Activando micrófono...';
        _segundosSesion = 0;
      });

      _cronometroSesion
        ..reset()
        ..start();
      _relojSesion = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_escuchando) return;
        final transcurridos = _cronometroSesion.elapsed.inSeconds;
        setState(() => _segundosSesion = transcurridos);
        if (widget.esPlanFree && transcurridos >= _duracionMaximaFreeSeg) {
          _detenerEscucha(limite: true);
        }
      });
      await _iniciarNuevoFragmento();
    } catch (e) {
      if (mounted) {
        setState(() {
          _escuchando = false;
          _estado = 'No se pudo iniciar el micrófono';
        });
      }
      _relojSesion?.cancel();
      _cronometroSesion.stop();
      await recorder.dispose();
      _recorder = null;
      await _finalizarSesionServidor();
      _mostrarMensaje('Error al iniciar la grabación: $e');
    }
  }

  Future<void> _iniciarNuevoFragmento() async {
    final recorder = _recorder;
    if (recorder == null || !_escuchando || !mounted) return;

    final directorio = await getTemporaryDirectory();
    final ruta =
        '${directorio.path}/pilot_lingo_${DateTime.now().microsecondsSinceEpoch}.m4a';

    _inicioFragmento = DateTime.now();
    _inicioVoz = null;
    _ultimaVoz = null;
    _vozActiva = false;
    _muestrasVoz = 0;
    _picoVozDbfs = -160.0;
    _envioForzado = false;

    await recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 32000,
        sampleRate: 16000,
        numChannels: 1,
        autoGain: false,
        echoCancel: true,
        noiseSuppress: true,
      ),
      path: ruta,
    );

    await _amplitudeSubscription?.cancel();
    _amplitudeSubscription = recorder
        .onAmplitudeChanged(const Duration(milliseconds: 250))
        .listen(_procesarAmplitud);

    if (mounted && _escuchando) {
      setState(() => _estado = 'Escuchando al interlocutor...');
    }
  }

  void _procesarAmplitud(Amplitude amplitud) {
    if (!_escuchando || _rotandoFragmento || _inicioFragmento == null) return;

    final ahora = DateTime.now();
    final nivel = amplitud.current;
    if (!nivel.isFinite) return;

    // Ruido de fondo: baja rápido hacia los momentos más silenciosos y sube
    // despacio, así sigue al lugar sin confundir la voz con ruido.
    final ruidoPrevio = _ruidoFondoDbfs ?? nivel;
    final ruido = nivel < ruidoPrevio
        ? ruidoPrevio + (nivel - ruidoPrevio) * 0.3
        : ruidoPrevio + (nivel - ruidoPrevio) * (_vozActiva ? 0.005 : 0.03);
    _ruidoFondoDbfs = ruido;

    final umbralInicio = (ruido + _margenInicioVozDb)
        .clamp(_umbralInicioMinimoDbfs, _umbralInicioMaximoDbfs)
        .toDouble();
    final umbralContinuidad = math.max(
      ruido + _margenContinuidadVozDb,
      _picoVozDbfs - _caidaDesdePicoDb,
    );
    final superaUmbral =
        nivel >= (_vozActiva ? umbralContinuidad : umbralInicio);
    if (_vozActiva && nivel > _picoVozDbfs) _picoVozDbfs = nivel;

    if (superaUmbral) {
      _muestrasVoz++;
      if (_muestrasVoz >= 2) {
        if (!_vozActiva) _picoVozDbfs = nivel;
        _vozActiva = true;
        _inicioVoz ??= ahora;
        _ultimaVoz = ahora;
        if (mounted && _estado != 'Interlocutor hablando...') {
          setState(() => _estado = 'Interlocutor hablando...');
        }
      }
    } else {
      _muestrasVoz = 0;
      final ultima = _ultimaVoz;
      if (_vozActiva &&
          ultima != null &&
          ahora.difference(ultima).inMilliseconds >= _silencioParaEnviarMs) {
        _solicitarRotacion();
        return;
      }
    }

    // Corte técnico: la conversación no termina; el audio se encola y
    // se abre inmediatamente otro archivo para continuar escuchando.
    if (ahora.difference(_inicioFragmento!).inSeconds >=
        _duracionMaximaFragmentoSeg) {
      _solicitarRotacion();
    }
  }

  // Botón "Forzar respuesta": envía ya lo escuchado sin esperar el silencio.
  void _forzarRespuesta() {
    if (!_escuchando || _rotandoFragmento) return;
    _envioForzado = true;
    _solicitarRotacion();
  }

  void _solicitarRotacion() {
    if (!_escuchando || _rotandoFragmento) return;
    _procesoRotacion = _rotarFragmento();
  }

  Future<void> _rotarFragmento() async {
    if (_rotandoFragmento || !_escuchando) return;
    _rotandoFragmento = true;
    String? ruta;
    try {
      await _amplitudeSubscription?.cancel();
      _amplitudeSubscription = null;
      final recorder = _recorder;
      if (recorder != null && await recorder.isRecording()) {
        ruta = await recorder.stop();
      }

      final inicio = _inicioFragmento;
      final inicioVoz = _inicioVoz;
      final ultimaVoz = _ultimaVoz;
      final duracionMs = inicio == null
          ? 0
          : DateTime.now().difference(inicio).inMilliseconds;
      final duracionVozMs = inicioVoz == null || ultimaVoz == null
          ? 0
          : ultimaVoz.difference(inicioVoz).inMilliseconds;
      final contieneVoz =
          (_envioForzado && duracionMs >= _duracionMinimaVozMs) ||
          (_vozActiva &&
              inicioVoz != null &&
              duracionVozMs >= _duracionMinimaVozMs &&
              duracionMs >= _duracionMinimaVozMs);

      if (ruta != null && contieneVoz && await File(ruta).exists()) {
        _colaAudio.add(
          _FragmentoAudio(
            ruta: ruta,
            segundosAudio: duracionMs / 1000.0,
            segundosSesion: _cronometroSesion.elapsed.inSeconds,
            contieneVoz: true,
          ),
        );
        _iniciarProcesamientoCola();
      } else if (ruta != null) {
        final f = File(ruta);
        if (await f.exists()) await f.delete();
      }

      if (_escuchando && mounted && !_limiteAlcanzado) {
        await _iniciarNuevoFragmento();
      }
    } catch (e) {
      _mostrarMensaje('No se pudo continuar la captura de audio: $e');
      if (mounted) {
        setState(() {
          _escuchando = false;
          _estado = 'Escucha interrumpida';
        });
      }
    } finally {
      _rotandoFragmento = false;
      if (!_escuchando) _iniciarProcesamientoCola();
    }
  }

  void _iniciarProcesamientoCola() {
    if (_procesandoCola || _colaAudio.isEmpty) return;
    _procesoCola = _procesarCola();
  }

  Future<void> _procesarCola() async {
    if (_procesandoCola) return;
    _procesandoCola = true;
    if (mounted) setState(() => _analizando = true);
    try {
      while (_colaAudio.isNotEmpty) {
        final fragmento = _colaAudio.removeFirst();
        try {
          if (mounted && !_escuchando) {
            setState(() => _estado = 'Procesando audio pendiente...');
          }
          await _enviarAudio(
            fragmento.ruta,
            fragmento.segundosAudio,
            fragmento.segundosSesion,
          );
          final archivo = File(fragmento.ruta);
          if (await archivo.exists()) await archivo.delete();
        } catch (e) {
          // Copiar a almacenamiento persistente: los temporales del sistema
          // pueden limpiarse automáticamente y no deben ser el único respaldo.
          try {
            final base = await getApplicationSupportDirectory();
            final pendientes = Directory(
              '${base.path}/PilotLingoIA/$_userId/audio_pendiente',
            );
            if (!await pendientes.exists()) {
              await pendientes.create(recursive: true);
            }
            final nombre = fragmento.ruta.split(Platform.pathSeparator).last;
            final respaldo = await File(fragmento.ruta)
                .copy('${pendientes.path}/$nombre');
            _mostrarMensaje(
              'No se pudo enviar el fragmento. Audio guardado para recuperación en: ${respaldo.path}',
            );
          } catch (errorRespaldo) {
            _mostrarMensaje(
              'Falló el envío y no se pudo respaldar el audio: $e / $errorRespaldo',
            );
          }
        }
      }
    } finally {
      _procesandoCola = false;
      if (mounted) setState(() => _analizando = false);
      if (_colaAudio.isNotEmpty) _iniciarProcesamientoCola();
      if (!_escuchando && mounted && !_finalizando) {
        setState(() => _estado = 'Escucha detenida');
      }
    }
  }

  Future<void> _enviarAudio(
    String ruta,
    double segundosAudio,
    int segundosSesion,
  ) async {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    if (token == null) {
      _mostrarMensaje('La sesión de usuario ha expirado.');
      throw Exception('Sesión de usuario expirada.');
    }

    final bytes = await File(ruta).readAsBytes();
    if (bytes.isEmpty) throw Exception('El fragmento de audio está vacío.');

    if (mounted && _idiomaSesion.isEmpty) {
      setState(() => _identificandoIdioma = true);
    }

    // Se pide la respuesta en streaming: el servidor envía una línea JSON
    // por evento (idioma, cada frase, final) para mostrarla apenas llega.
    final cliente = http.Client();
    try {
      final solicitud = http.Request('POST', Uri.parse(kProcesarAudioUrl))
        ..headers.addAll({
          'Content-Type': 'application/json',
          'apikey': kSupabasePublishableKey,
          'Authorization': 'Bearer $token',
        })
        ..body = jsonEncode({
          'usuario_id': _userId,
          'audio_base64': base64Encode(bytes),
          'mime_type': 'audio/mp4',
          'segundos_audio': double.parse(segundosAudio.toStringAsFixed(2)),
          'contexto': widget.contexto,
          'notas_usuario': widget.notas,
          'documentos_contexto': widget.documentosContexto,
          'stream': true,
          if (_idiomaSesion.isNotEmpty) 'idioma_sesion': _idiomaSesion,
          // Para reconocer cuando el usuario lee la respuesta sugerida.
          'sugerencia_anterior': [
            for (final l in _lineasBilingues) l['respuesta'] ?? '',
          ],
        });

      final response = await cliente
          .send(solicitud)
          .timeout(const Duration(seconds: 25));
      final tipo = response.headers['content-type'] ?? '';

      if (response.statusCode == 200 && tipo.contains('ndjson')) {
        await _leerRespuestaEnVivo(response);
        return;
      }

      // Respuesta normal (errores, sin saldo, límite de tiempo, etc.).
      final texto = await response.stream.bytesToString().timeout(
        const Duration(seconds: 25),
      );
      await _procesarRespuestaJson(response.statusCode, texto);
    } finally {
      cliente.close();
      if (mounted && _identificandoIdioma) {
        setState(() => _identificandoIdioma = false);
      }
    }
  }

  // Lee los eventos del servidor a medida que llegan.
  Future<void> _leerRespuestaEnVivo(http.StreamedResponse response) async {
    var nuevaRespuesta = true;
    final lineas = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .timeout(const Duration(seconds: 25));

    await for (final linea in lineas) {
      if (linea.trim().isEmpty) continue;
      Map<String, dynamic> evento;
      try {
        evento = Map<String, dynamic>.from(jsonDecode(linea) as Map);
      } catch (_) {
        continue;
      }
      if (!mounted) return;

      // Primer contenido de una respuesta nueva: reemplaza la anterior.
      void iniciarNueva() {
        if (!nuevaRespuesta) return;
        nuevaRespuesta = false;
        _lineasBilingues = [];
        _resumenInterlocutor = '';
        _estrategia = '';
        _respuestaLocal = false;
        _estado = 'Respondiendo…';
      }

      switch (evento['tipo']) {
        case 'idioma':
          final idioma = (evento['idioma_detectado'] ?? '').toString();
          setState(() {
            _identificandoIdioma = false;
            if (_idiomaSesion.isEmpty && idioma.isNotEmpty) {
              _idiomaSesion = idioma;
              _idiomaDetectado = idioma;
            }
          });
          break;
        case 'transcripcion':
          // Camino B: si lo que dijo el interlocutor coincide con una
          // pregunta frecuente, se muestra su respuesta guardada y se
          // corta la respuesta de Gemini (salir del bucle la cancela).
          final dicho = (evento['transcripcion_interlocutor'] ?? '').toString();
          final faq = widget.faq.isEmpty
              ? null
              : buscarFaqCoincidente(dicho, widget.faq);
          if (faq != null) {
            setState(() {
              nuevaRespuesta = true;
              iniciarNueva();
              _respuestaLocal = true;
              _resumenInterlocutor = faq.preguntaEs.isNotEmpty
                  ? faq.preguntaEs
                  : faq.pregunta;
              _estrategia = faq.estrategiaEs;
              _lineasBilingues = [
                for (final l in faq.lineas) Map<String, String>.from(l),
              ];
              _estado = _escuchando
                  ? '⚡ Respuesta rápida local. Continúo escuchando...'
                  : '⚡ Respuesta rápida local.';
            });
            return;
          }
          break;
        case 'resumen':
          setState(() {
            iniciarNueva();
            _resumenInterlocutor = (evento['resumen_interlocutor_es'] ?? '')
                .toString();
          });
          break;
        case 'estrategia':
          setState(() {
            iniciarNueva();
            _estrategia = (evento['estrategia_es'] ?? '').toString();
          });
          break;
        case 'linea':
          setState(() {
            iniciarNueva();
            _lineasBilingues = [
              ..._lineasBilingues,
              {
                'respuesta': (evento['linea_respuesta'] ?? '').toString(),
                'espanol': (evento['traduccion_linea_es'] ?? '').toString(),
              },
            ];
          });
          break;
        case 'final':
          if (evento['es_accionable'] == true) {
            final finales = _convertirLineas(
              evento['respuesta_bilingue_lineas'],
            );
            final idioma = (evento['idioma_detectado'] ?? '').toString();
            setState(() {
              if (_idiomaSesion.isEmpty && idioma.isNotEmpty) {
                _idiomaSesion = idioma;
              }
              _idiomaDetectado = _idiomaSesion.isNotEmpty
                  ? _idiomaSesion
                  : idioma;
              _respuestaLocal = false;
              _resumenInterlocutor = (evento['resumen_interlocutor_es'] ?? '')
                  .toString();
              _estrategia = (evento['estrategia_es'] ?? '').toString();
              if (finales.isNotEmpty) _lineasBilingues = finales;
              _estado = _escuchando
                  ? 'Respuesta lista. Continúo escuchando...'
                  : 'Intervención analizada.';
            });
          } else if (evento['habla_usuario'] == true) {
            // Era el usuario hablando: se mantiene la sugerencia en pantalla.
            setState(
              () => _estado = 'Hablaba el usuario: se mantiene la sugerencia.',
            );
          } else if (!_escuchando) {
            setState(() => _estado = 'Audio recibido.');
          }
          break;
        case 'error':
          final error = (evento['error'] ?? 'Error desconocido').toString();
          _mostrarMensaje('No se pudo analizar: $error');
          setState(() => _estado = 'Error al procesar un fragmento.');
          throw Exception(error);
      }
    }
  }

  List<Map<String, String>> _convertirLineas(dynamic rawLineas) {
    final lineas = <Map<String, String>>[];
    if (rawLineas is List) {
      for (final item in rawLineas) {
        if (item is Map) {
          lineas.add({
            'respuesta':
                (item['linea_respuesta'] ?? item['linea_ingles_sencillo'] ?? '')
                    .toString(),
            'espanol': (item['traduccion_linea_es'] ?? '').toString(),
          });
        }
      }
    }
    return lineas;
  }

  Future<void> _procesarRespuestaJson(int statusCode, String texto) async {
    dynamic decoded;
    try {
      decoded = texto.isNotEmpty ? jsonDecode(texto) : {};
    } catch (_) {
      decoded = {};
    }
    final body = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
    final codigo = (body['codigo'] ?? '').toString();

    const codigosFin = {
      'LIMITE_SESION_FREE_20MIN',
      'SIN_SALDO',
      'PLAN_VENCIDO',
      'SIN_SESION',
      'PLAN_NO_ENCONTRADO',
    };
    if (codigosFin.contains(codigo)) {
      // El servidor ya cerró la sesión: no hace falta finalizarla.
      _sesionServidorActiva = false;
      _limiteAlcanzado = true;
      _escuchando = false;
      _relojSesion?.cancel();
      _cronometroSesion.stop();
      await _amplitudeSubscription?.cancel();
      _amplitudeSubscription = null;
      final recorder = _recorder;
      if (recorder != null && await recorder.isRecording()) {
        final ruta = await recorder.stop();
        if (ruta != null) {
          final archivo = File(ruta);
          if (await archivo.exists()) await archivo.delete();
        }
      }
      _colaAudio.clear();
      if (mounted) setState(() => _estado = _mensajeCodigo(codigo));
      return;
    }

    if (statusCode != 200) {
      _mostrarMensaje('Error $statusCode: ${body['error'] ?? texto}');
      if (mounted) setState(() => _estado = 'Error al procesar un fragmento.');
      throw Exception('HTTP $statusCode: ${body['error'] ?? texto}');
    }

    final lineas = _convertirLineas(body['respuesta_bilingue_lineas']);

    if (mounted && body['es_accionable'] == true) {
      setState(() {
        _idiomaDetectado = (body['idioma_detectado'] ?? '').toString();
        _respuestaLocal = false;
        _resumenInterlocutor = (body['resumen_interlocutor_es'] ?? '')
            .toString();
        _estrategia = (body['estrategia_es'] ?? '').toString();
        _lineasBilingues = lineas;
        _estado = _escuchando
            ? 'Respuesta lista. Continúo escuchando...'
            : 'Intervención analizada.';
      });
    } else if (mounted && !_escuchando) {
      setState(() => _estado = 'Audio recibido.');
    }
  }

  Future<void> _detenerEscucha({bool limite = false}) async {
    if (_finalizando) return;
    _finalizando = true;
    _limiteAlcanzado = _limiteAlcanzado || limite;
    if (mounted) {
      setState(() {
        _escuchando = false;
        _estado = 'Finalizando captura y procesando cola...';
      });
    }
    _relojSesion?.cancel();
    _cronometroSesion.stop();

    try {
      // Esperar una rotación que ya estuviera en curso antes de cerrar el micrófono.
      await _procesoRotacion;
      // Detener y guardar el último fragmento antes de vaciar la cola.
      if (_recorder != null && await _recorder!.isRecording()) {
        await _rotarFragmentoFinal();
      }
      await _amplitudeSubscription?.cancel();
      _amplitudeSubscription = null;
      _iniciarProcesamientoCola();
      // Esperar directamente el proceso de cola para cerrar la sesión
      // solo cuando todos los fragmentos pendientes hayan terminado.
      while (_procesoCola != null) {
        final procesoPendiente = _procesoCola;
        if (procesoPendiente == null) break;
        await procesoPendiente;
        if (_colaAudio.isEmpty && !_procesandoCola) break;
        _iniciarProcesamientoCola();
      }
      final recorder = _recorder;
      _recorder = null;
      if (recorder != null) await recorder.dispose();
    } catch (e) {
      _mostrarMensaje('La sesión se detuvo con una advertencia: $e');
    }

    // Cerrar la sesión en el servidor cuando ya no quedan fragmentos:
    // aquí se cobra el tiempo final de la sesión.
    await _finalizarSesionServidor();

    if (!mounted) return;
    Navigator.of(context).pop(_limiteAlcanzado);
  }

  Future<void> _rotarFragmentoFinal() async {
    await _amplitudeSubscription?.cancel();
    _amplitudeSubscription = null;
    final recorder = _recorder;
    final ruta = recorder == null ? null : await recorder.stop();
    final inicio = _inicioFragmento;
    final inicioVoz = _inicioVoz;
    final ultimaVoz = _ultimaVoz;
    final duracionMs = inicio == null
        ? 0
        : DateTime.now().difference(inicio).inMilliseconds;
    final duracionVozMs = inicioVoz == null || ultimaVoz == null
        ? 0
        : ultimaVoz.difference(inicioVoz).inMilliseconds;
    if (ruta != null &&
        _vozActiva &&
        inicioVoz != null &&
        duracionVozMs >= _duracionMinimaVozMs &&
        duracionMs >= _duracionMinimaVozMs &&
        await File(ruta).exists()) {
      _colaAudio.add(
        _FragmentoAudio(
          ruta: ruta,
          segundosAudio: duracionMs / 1000.0,
          segundosSesion: _cronometroSesion.elapsed.inSeconds,
          contieneVoz: true,
        ),
      );
    } else if (ruta != null) {
      final archivo = File(ruta);
      if (await archivo.exists()) await archivo.delete();
    }
  }

  String _formatearTiempo(int segundos) {
    final minutos = (segundos ~/ 60).toString().padLeft(2, '0');
    final resto = (segundos % 60).toString().padLeft(2, '0');
    return '$minutos:$resto';
  }

  void _mostrarMensaje(String mensaje) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(mensaje)));
  }

  Widget _tarjetaOscura({
    required String titulo,
    required Widget contenido,
    IconData? icono,
  }) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1B2638),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF33445F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icono != null) ...[
                Icon(icono, color: const Color(0xFF80CBC4), size: 19),
                const SizedBox(width: 8),
              ],
              Text(
                titulo,
                style: const TextStyle(
                  color: Color(0xFFB8C7DC),
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          contenido,
        ],
      ),
    );
  }

  // Estado visible de la escucha: color, ícono y texto grandes.
  ({Color color, IconData icono, String titulo, bool animado}) _faseActual() {
    if (_finalizando) {
      return (
        color: const Color(0xFF90A4AE),
        icono: Icons.hourglass_top,
        titulo: 'FINALIZANDO',
        animado: true,
      );
    }
    if (_escuchando && _vozActiva) {
      return (
        color: const Color(0xFF66BB6A),
        icono: Icons.record_voice_over,
        titulo: 'ESCUCHANDO INTERVENCIÓN',
        animado: true,
      );
    }
    if (_analizando) {
      return (
        color: const Color(0xFFFFB74D),
        icono: Icons.auto_awesome,
        titulo: 'ANALIZANDO RESPUESTA',
        animado: true,
      );
    }
    if (_escuchando) {
      return (
        color: const Color(0xFF4DD0E1),
        icono: Icons.hearing,
        titulo: 'ESCUCHANDO',
        animado: true,
      );
    }
    return (
      color: const Color(0xFF78909C),
      icono: Icons.mic_off,
      titulo: 'EN PAUSA',
      animado: false,
    );
  }

  Widget _indicadorEstado() {
    final fase = _faseActual();
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      decoration: BoxDecoration(
        color: fase.color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: fase.color, width: 2),
      ),
      child: Column(
        children: [
          Row(
            children: [
              AnimatedBuilder(
                animation: _pulso,
                builder: (context, child) {
                  final escala = fase.animado ? 1.0 + 0.18 * _pulso.value : 1.0;
                  return Transform.scale(scale: escala, child: child);
                },
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: fase.color,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(fase.icono, color: Colors.black87, size: 30),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fase.titulo,
                      style: TextStyle(
                        color: fase.color,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _estado,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    _formatearTiempo(_segundosSesion),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1,
                    ),
                  ),
                  if (widget.esPlanFree)
                    const Text(
                      'máx. 20:00',
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                ],
              ),
            ],
          ),
          if (_analizando) ...[
            const SizedBox(height: 14),
            LinearProgressIndicator(
              color: fase.color,
              backgroundColor: const Color(0xFF33445F),
              minHeight: 5,
              borderRadius: BorderRadius.circular(3),
            ),
          ],
        ],
      ),
    );
  }

  // El idioma se actualiza con cada intervención: mientras alguien habla
  // o se analiza, se indica para que no parezca congelado.
  Widget _contenidoIdioma() {
    if (_idiomaSesion.isNotEmpty) {
      return Row(
        children: [
          Expanded(
            child: Text(
              _idiomaSesion,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const Icon(Icons.lock_outline, color: Colors.white38, size: 16),
          const SizedBox(width: 4),
          const Text(
            'fijo en esta sesión',
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      );
    }
    final hablando = _escuchando && _vozActiva;
    final esperando = hablando || (_analizando && _identificandoIdioma);
    if (!esperando) {
      return Text(
        _idiomaDetectado.isEmpty
            ? 'Aún no se ha detectado un idioma.'
            : _idiomaDetectado,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      );
    }
    return Row(
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Color(0xFF80CBC4),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            hablando ? 'Captando la intervención…' : 'Identificando idioma…',
            style: const TextStyle(
              color: Color(0xFF80CBC4),
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // El botón "atrás" de Android también debe detener y cerrar la sesión.
    return PopScope(
      canPop: !_escuchando && !_finalizando && !_sesionServidorActiva,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_finalizando) _detenerEscucha();
      },
      child: _construirPantalla(context),
    );
  }

  Widget _construirPantalla(BuildContext context) {
    return Theme(
      data: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B1220),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF111C2D),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF80CBC4),
          secondary: Color(0xFF80CBC4),
          surface: Color(0xFF1B2638),
        ),
      ),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Pilot Lingo IA · Copiloto en vivo'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: _finalizando ? null : () => _detenerEscucha(),
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Botón principal arriba, siempre visible.
              if (!_escuchando)
                SizedBox(
                  height: 56,
                  child: ElevatedButton.icon(
                    onPressed: _finalizando
                        ? null
                        : (_limiteAlcanzado
                              ? () => Navigator.of(context).pop(true)
                              : _iniciarEscucha),
                    icon: Icon(
                      _finalizando
                          ? Icons.hourglass_top
                          : (_limiteAlcanzado ? Icons.arrow_back : Icons.mic),
                      size: 26,
                    ),
                    label: Text(
                      _finalizando
                          ? 'Finalizando...'
                          : (_limiteAlcanzado
                                ? 'Volver a configuración'
                                : 'Iniciar escucha'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF26A69A),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                )
              else
                SizedBox(
                  height: 56,
                  child: OutlinedButton.icon(
                    onPressed: () => _detenerEscucha(),
                    icon: const Icon(Icons.stop_circle_outlined, size: 26),
                    label: const Text(
                      'Detener sesión',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(
                        color: Color(0xFFEF9A9A),
                        width: 2,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ),
              if (_escuchando) ...[
                const SizedBox(height: 10),
                Center(
                  child: OutlinedButton(
                    onPressed: _rotandoFragmento ? null : _forzarRespuesta,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white60,
                      side: const BorderSide(color: Colors.white30),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'FORZAR RESPUESTA',
                      style: TextStyle(fontSize: 12, letterSpacing: 0.5),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Respuesta automática activa. Solo para apuros',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
              const SizedBox(height: 14),
              _indicadorEstado(),
              const SizedBox(height: 14),
              _tarjetaOscura(
                titulo: 'IDIOMA DETECTADO AUTOMÁTICAMENTE',
                icono: Icons.language,
                contenido: _contenidoIdioma(),
              ),
              if (_resumenInterlocutor.isNotEmpty)
                _tarjetaOscura(
                  titulo: 'RESUMEN DEL INTERLOCUTOR',
                  icono: Icons.forum_outlined,
                  contenido: Text(
                    _resumenInterlocutor,
                    style: const TextStyle(color: Colors.white, fontSize: 15),
                  ),
                ),
              if (_estrategia.isNotEmpty)
                _tarjetaOscura(
                  titulo: 'ESTRATEGIA SUGERIDA',
                  icono: Icons.lightbulb_outline,
                  contenido: Text(
                    _estrategia,
                    style: const TextStyle(
                      color: Color(0xFFFFE0A3),
                      fontSize: 15,
                    ),
                  ),
                ),
              if (_respuestaLocal && _lineasBilingues.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x2281D130),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0x6681D130)),
                    ),
                    child: const Text(
                      '⚡ Respuesta rápida local',
                      style: TextStyle(
                        color: Color(0xFFB8EC86),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              if (_lineasBilingues.isNotEmpty)
                _tarjetaOscura(
                  titulo:
                      'RESPUESTA SUGERIDA · ${_idiomaDetectado.toUpperCase()}',
                  icono: Icons.translate,
                  contenido: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (int i = 0; i < _lineasBilingues.length; i++) ...[
                        if (i > 0)
                          const Divider(color: Color(0xFF33445F), height: 22),
                        Text(
                          _lineasBilingues[i]['respuesta'] ?? '',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _lineasBilingues[i]['espanol'] ?? '',
                          style: const TextStyle(
                            color: Color(0xFF9FB1C8),
                            fontSize: 14,
                          ),
                        ),
                      ],
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => reportarRespuestaIa(
                            context,
                            origen: 'en_vivo',
                            contenido: {
                              'idioma': _idiomaDetectado,
                              'resumen': _resumenInterlocutor,
                              'estrategia': _estrategia,
                              'lineas': _lineasBilingues,
                              'respuesta_local': _respuestaLocal,
                            },
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: const Color(0xFF9FB1C8),
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.flag_outlined, size: 16),
                          label: const Text(
                            'Reportar',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
