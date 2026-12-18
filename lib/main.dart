import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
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

const int kMaxCaracteresDocumentos = 1800;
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
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
        useMaterial3: true,
      ),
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
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const CopilotScreen()),
    );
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
            onPressed: () => Navigator.of(ctx).pop(correoController.text.trim()),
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
      if (mounted) setState(() => _errorMsg = 'No se pudo enviar el correo: $e');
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
      appBar: AppBar(title: const Text('Pilot Lingo IA — Acceso')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Asesoría experta en tiempo real para reuniones y entrevistas multilingües.',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 50,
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
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
          const SizedBox(height: 20),
          const Row(
            children: [
              Expanded(child: Divider()),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Text('o con tu correo'),
              ),
              Expanded(child: Divider()),
            ],
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Correo electrónico',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Contraseña',
              border: OutlineInputBorder(),
            ),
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
            const SizedBox(height: 12),
            Text(_errorMsg!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _loading ? null : _submit,
            child: Text(
              _loading
                  ? 'Procesando...'
                  : (_isRegister ? 'Crear cuenta' : 'Iniciar sesión'),
            ),
          ),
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
        ],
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Contraseña actualizada.')),
      );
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
  final String id; // ID de la suscripción en Google Play = plan_actual
  final String nombre;
  final int horas;
  final bool anual;
  final String precioReferencia; // se muestra si Google Play no responde

  const PlanPago({
    required this.id,
    required this.nombre,
    required this.horas,
    required this.anual,
    required this.precioReferencia,
  });

  /// Horas por mes, para saber si un cambio de plan es una mejora.
  double get horasPorMes => anual ? horas / 12 : horas.toDouble();
}

// Planes aprobados el 18 de diciembre de 2026. Las horas deben coincidir
// con las de la Edge Function sincronizar-plan.
const List<PlanPago> kPlanesPago = [
  PlanPago(
    id: 'premium_mensual',
    nombre: 'Premium Mensual',
    horas: 15,
    anual: false,
    precioReferencia: 'US\$ 5,99',
  ),
  PlanPago(
    id: 'premium_anual',
    nombre: 'Premium Anual',
    horas: 120,
    anual: true,
    precioReferencia: 'US\$ 39,99',
  ),
  PlanPago(
    id: 'super_premium_mensual',
    nombre: 'Super Premium Mensual',
    horas: 80,
    anual: false,
    precioReferencia: 'US\$ 24,99',
  ),
  PlanPago(
    id: 'super_premium_anual',
    nombre: 'Super Premium Anual',
    horas: 650,
    anual: true,
    precioReferencia: 'US\$ 199,99',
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
  return buscarPlanPago(id)?.nombre ?? id;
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

  bool get _planActualEsDeTienda =>
      (widget.planData?['suscripcion_producto'] ?? '').toString().isNotEmpty;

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

    // Si ya paga otro plan, se reemplaza (Google no cobra los dos).
    // Mejora (más horas por mes): cambia ya, con crédito del tiempo pagado.
    // Rebaja: cambia cuando termina el periodo que ya pagó.
    StoreProductChangeInfo? cambio;
    final actual = buscarPlanPago(_planActual);
    if (actual != null && actual.id != plan.id && _planActualEsDeTienda) {
      cambio = StoreProductChangeInfo(
        actual.id,
        replacementMode: plan.horasPorMes > actual.horasPorMes
            ? StoreReplacementMode.withTimeProration
            : StoreReplacementMode.deferred,
      );
    }

    setState(() {
      _comprando = true;
      _aviso = null;
    });

    try {
      await Purchases.purchase(
        PurchaseParams.package(paquete, productChangeInfo: cambio),
      );
      await sincronizarPlanServidor();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cambio?.replacementMode == StoreReplacementMode.deferred
                ? 'Listo. Tu plan cambiará a ${plan.nombre} al terminar el periodo actual.'
                : '¡Gracias! Ya tienes ${plan.nombre}.',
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
              'El pago quedó pendiente. Tu plan se activará cuando Google lo confirme.';
        } else if (codigo == PurchasesErrorCode.productAlreadyPurchasedError) {
          _aviso = 'Ya tienes este plan. Prueba "Restaurar compras".';
        } else {
          _aviso = 'No se pudo completar la compra: ${e.message}';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _aviso = 'No se pudo completar la compra: $e');
    } finally {
      if (mounted) setState(() => _comprando = false);
    }
  }

  Future<void> _restaurar() async {
    setState(() {
      _comprando = true;
      _aviso = null;
    });
    try {
      await Purchases.restorePurchases();
      await sincronizarPlanServidor();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Compras restauradas.')),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _aviso = 'No se pudieron restaurar: $e');
    } finally {
      if (mounted) setState(() => _comprando = false);
    }
  }

  Future<void> _gestionarSuscripcion() async {
    final producto = _planActual;
    final url = Uri.parse(
      'https://play.google.com/store/account/subscriptions'
      '?sku=$producto&package=$kPaqueteAndroid',
    );
    final ok = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      setState(() => _aviso = 'No se pudo abrir Google Play.');
    }
  }

  Widget _tarjetaPlanActual() {
    final datos = widget.planData;
    final esFree = _planActual == 'free';
    final total = (datos?['minutos_bolsa_totales'] as num?)?.toDouble() ?? 0;
    final usados = (datos?['minutos_consumidos'] as num?)?.toDouble() ?? 0;
    final restantes = (total - usados).clamp(0.0, total);
    final vence = formatearFecha(datos?['fecha_vencimiento']?.toString());
    final renueva = datos?['suscripcion_renueva'];

    String detalle;
    if (esFree) {
      final sesiones = (datos?['sesiones_free_restantes'] as num?)?.toInt() ?? 0;
      detalle = 'Te quedan $sesiones de 5 sesiones gratis de 20 minutos.';
    } else {
      detalle = 'Te quedan ${(restantes / 60).toStringAsFixed(1)} de '
          '${(total / 60).toStringAsFixed(0)} horas.';
      if (vence.isNotEmpty) {
        detalle += renueva == false
            ? '\nCancelado: termina el $vence.'
            : '\nSe renueva el $vence.';
      }
    }

    return Card(
      color: Colors.blue.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Tu plan actual', style: TextStyle(color: Colors.black54)),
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
    final periodo = plan.anual ? 'año' : 'mes';

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: esActual ? const Color(0xFF1565C0) : Colors.black12,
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
              '$precio por $periodo',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            Text(
              '${plan.horas} horas de copiloto por $periodo'
              '${plan.anual ? ' (se entregan todas al comprar)' : ''}',
              style: const TextStyle(color: Colors.black54),
            ),
            const SizedBox(height: 10),
            ElevatedButton(
              onPressed: (esActual || paquete == null || _comprando)
                  ? null
                  : () => _comprar(plan),
              child: Text(
                esActual
                    ? 'Plan actual'
                    : (paquete == null ? 'No disponible aún' : 'Elegir este plan'),
              ),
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
            'Las suscripciones se cobran con tu cuenta de Google Play y se '
            'renuevan automáticamente al final de cada periodo. Puedes '
            'cancelarlas cuando quieras en Google Play; el plan sigue activo '
            'hasta el final del periodo pagado. Las horas que no uses no se '
            'acumulan para el periodo siguiente.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              TextButton(
                onPressed: (_comprando || kRevenueCatGoogleApiKey.isEmpty)
                    ? null
                    : _restaurar,
                child: const Text('Restaurar compras'),
              ),
              if (_planActual != 'free' && _planActualEsDeTienda)
                TextButton(
                  onPressed: _gestionarSuscripcion,
                  child: const Text('Gestionar suscripción'),
                ),
            ],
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

  DocumentoLocal({
    required this.id,
    required this.nombre,
    required this.ruta,
    required this.texto,
    required this.bytes,
    this.activo = true,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'nombre': nombre,
      'ruta': ruta,
      'texto': texto,
      'bytes': bytes,
      'activo': activo,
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

  String _contextoSeleccionado = 'Conversación general';

  final _notasController = TextEditingController();

  Map<String, dynamic>? _planData;
  String? _planError;

  bool _loadingPlan = true;
  bool _loadingDocumentos = true;

  final List<DocumentoLocal> _documentos = [];

  bool _mostrarPanelPlanes = false;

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

  int get _maxDocsPermitidos => _esPlanPago ? 5 : 1;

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
        _esPlanPago ? 'Tu plan permite conservar hasta 5 documentos.' : 'El plan Free permite conservar 1 documento. Elimina el actual para agregar otro.',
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

  String _construirDocumentosContexto() {
    final activos = _documentos.where((d) => d.activo).toList();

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

      if (caracteresUsados + costo <= kMaxCaracteresDocumentos) {
        seleccionados.add(candidato);
        caracteresUsados += costo;
        continue;
      }

      // Aprovechar el espacio restante con un truncamiento
      // que procure terminar en una palabra completa.
      final disponible =
          kMaxCaracteresDocumentos -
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

    if (resultado.length <= kMaxCaracteresDocumentos) {
      return resultado;
    }

    return resultado.substring(0, kMaxCaracteresDocumentos);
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
      final deTienda =
          (data?['suscripcion_producto'] ?? '').toString().isNotEmpty;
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

  String _textoBarraSaldo() {
    if (_loadingPlan) return 'Cargando saldo...';
    if (_planError != null) return _planError!;
    if (_planData == null) return 'Plan no encontrado';

    final planActual = (_planData!['plan_actual'] ?? 'free')
        .toString()
        .toLowerCase();

    if (planActual == 'free') {
      final sesiones =
          (_planData!['sesiones_free_restantes'] as num?)?.toInt() ?? 0;

      return 'Plan Free · Sesiones restantes: $sesiones/5 · '
          'Duración por sesión: 20 minutos · Toca para ver planes';
    }

    final totalMin =
        (_planData!['minutos_bolsa_totales'] as num?)?.toDouble() ?? 0.0;
    final usadosMin =
        (_planData!['minutos_consumidos'] as num?)?.toDouble() ?? 0.0;
    final restMin = (totalMin - usadosMin).clamp(0.0, totalMin);
    final horas = (restMin / 60).toStringAsFixed(1);

    final vence = formatearFecha(_planData!['fecha_vencimiento']?.toString());

    return 'Plan ${nombrePlan(planActual)} · '
        'Restante: $horas horas (${restMin.toStringAsFixed(0)} min)'
        '${vence.isNotEmpty ? ' · Hasta el $vence' : ''}';
  }

  // ----------------------------------------------------------
  // ABRIR COPILOTO EN VIVO
  // ----------------------------------------------------------

  Future<void> _abrirCopilotoEnVivo() async {
    if (_loadingPlan || _loadingDocumentos || _planData == null) {
      _mostrarMensaje('Espera a que se carguen tu plan y tus documentos.');
      return;
    }

    final planActual = (_planData?['plan_actual'] ?? 'free')
        .toString()
        .toLowerCase();

    final resultado = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => LiveCopilotScreen(
          contexto: _contextoSeleccionado,
          notas: _notasController.text.trim(),
          documentosContexto: _construirDocumentosContexto(),
          esPlanFree: planActual == 'free',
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

  Widget _buildPanelDocumentos() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Documentos de contexto',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              '${_documentos.length}/$_maxDocsPermitidos',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),

        const SizedBox(height: 4),

        Text(
          'Máximo ${_esPlanPago ? 15 : 5} MB por archivo · '
          'TXT, MD, PDF y DOCX',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
        ),

        const SizedBox(height: 8),

        if (_loadingDocumentos) const LinearProgressIndicator(),

        if (!_loadingDocumentos && _documentos.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Text(
              'Todavía no tienes documentos guardados. '
              'Puedes adjuntarlos aquí y se conservarán en tu teléfono para futuras sesiones.',
              style: TextStyle(fontSize: 13),
            ),
          ),

        for (final documento in _documentos)
          Card(
            margin: const EdgeInsets.only(top: 8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  Checkbox(
                    value: documento.activo,
                    onChanged: (valor) {
                      _cambiarEstadoDocumento(documento, valor ?? false);
                    },
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          documento.nombre,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${(documento.bytes / (1024 * 1024)).toStringAsFixed(2)} MB · '
                          '${documento.texto.length} caracteres extraídos',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        Text(
                          documento.activo
                              ? 'Activo para esta sesión'
                              : 'Guardado · No se enviará',
                          style: TextStyle(
                            fontSize: 11,
                            color: documento.activo
                                ? Colors.green.shade700
                                : Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Eliminar documento',
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                    onPressed: () {
                      _eliminarDocumento(documento);
                    },
                  ),
                ],
              ),
            ),
          ),

        const SizedBox(height: 8),

        OutlinedButton.icon(
          onPressed: (_loadingDocumentos || _loadingPlan)
              ? null
              : _adjuntarDocumentoLocal,
          icon: const Icon(Icons.attach_file),
          label: const Text('Adjuntar nuevo documento'),
        ),

        const SizedBox(height: 4),

        Text(
          'Los documentos permanecen en el almacenamiento privado del teléfono.',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
        ),
      ],
    );
  }

  // ----------------------------------------------------------
  // PANTALLA DE CONFIGURACIÓN (MODO CLARO)
  // ----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pilot Lingo IA'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Cerrar sesión',
            onPressed: () async {
              await cerrarSesionCompleta();
              if (!context.mounted) return;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginScreen()),
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Material(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _loadingPlan ? null : _abrirPlanes,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(
                      Icons.account_balance_wallet_outlined,
                      color: Color(0xFF1565C0),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _textoBarraSaldo(),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Color(0xFF1565C0)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          DropdownButtonFormField<String>(
            initialValue: _contextoSeleccionado,
            decoration: const InputDecoration(
              labelText: 'Contexto de la conversación',
              border: OutlineInputBorder(),
            ),
            items: _contextos
                .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                .toList(),
            onChanged: (val) {
              if (val != null) {
                setState(() => _contextoSeleccionado = val);
              }
            },
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _notasController,
            minLines: 5,
            maxLines: 7,
            textAlignVertical: TextAlignVertical.top,
            keyboardType: TextInputType.multiline,
            decoration: const InputDecoration(
              labelText: 'Notas para esta sesión (opcional)',
              hintText:
                  'Añade información que Pilot Lingo IA deba considerar...',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 18),
          _buildPanelDocumentos(),
          const SizedBox(height: 20),
          SizedBox(
            height: 52,
            child: ElevatedButton.icon(
              onPressed:
                  (_loadingPlan || _loadingDocumentos || _planData == null)
                  ? null
                  : _abrirCopilotoEnVivo,
              icon: const Icon(Icons.headset_mic),
              label: const Text(
                'Abrir copiloto en vivo',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Al entrar al copiloto podrás iniciar la escucha del micrófono. '
            'Las intervenciones se enviarán automáticamente cuando detecte una pausa.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
          if (_mostrarPanelPlanes) _buildPanelPlanes(),
        ],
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

  const LiveCopilotScreen({
    super.key,
    required this.contexto,
    required this.notas,
    required this.documentosContexto,
    required this.esPlanFree,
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
  // Umbrales dBFS: los valores de amplitud de record son negativos.
  static const double _umbralInicioVozDbfs = -30.0;
  static const double _umbralContinuidadVozDbfs = -37.0;
  static const int _silencioParaEnviarMs = 1400;
  static const int _duracionMinimaVozMs = 650;
  static const int _duracionMaximaFragmentoSeg = 39;
  static const int _duracionMaximaFreeSeg = 1200;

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
    final superaUmbral =
        nivel >=
        (_vozActiva ? _umbralContinuidadVozDbfs : _umbralInicioVozDbfs);

    if (superaUmbral) {
      _muestrasVoz++;
      if (_muestrasVoz >= 2) {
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
          _vozActiva &&
          inicioVoz != null &&
          duracionVozMs >= _duracionMinimaVozMs &&
          duracionMs >= _duracionMinimaVozMs;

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
      final texto = await response.stream
          .bytesToString()
          .timeout(const Duration(seconds: 25));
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
        case 'resumen':
          setState(() {
            iniciarNueva();
            _resumenInterlocutor =
                (evento['resumen_interlocutor_es'] ?? '').toString();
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
            final finales = _convertirLineas(evento['respuesta_bilingue_lineas']);
            final idioma = (evento['idioma_detectado'] ?? '').toString();
            setState(() {
              if (_idiomaSesion.isEmpty && idioma.isNotEmpty) {
                _idiomaSesion = idioma;
              }
              _idiomaDetectado =
                  _idiomaSesion.isNotEmpty ? _idiomaSesion : idioma;
              _resumenInterlocutor =
                  (evento['resumen_interlocutor_es'] ?? '').toString();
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
            hablando
                ? 'Captando la intervención…'
                : 'Identificando idioma…',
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
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              const Text(
                'La escucha continúa mientras Gemini procesa los fragmentos. Cada corte técnico es de hasta 39 segundos; el final de una intervención se detecta por una pausa.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
