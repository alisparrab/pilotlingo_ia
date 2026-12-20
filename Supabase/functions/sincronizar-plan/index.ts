// ============================================================
// Pilot Lingo IA · sincronizar-plan
//
// Pone en usuarios_planes el plan que la persona tiene pagado en
// Google Play. La fuente de verdad es RevenueCat: esta función le
// pregunta qué suscripción está activa y aplica el resultado con la
// función SQL aplicar_suscripcion.
//
// La llaman dos:
//   1. RevenueCat (webhook) en cada compra, renovación, cancelación
//      o vencimiento. Se reconoce por el secreto REVENUECAT_WEBHOOK_AUTH.
//   2. La app, justo después de comprar o restaurar, con la sesión
//      del usuario (Authorization: Bearer <token de Supabase>).
//
// Secretos necesarios en Supabase (Edge Functions → Secrets):
//   REVENUECAT_SECRET_KEY     clave secreta de RevenueCat (empieza con sk_)
//   REVENUECAT_WEBHOOK_AUTH   texto inventado; el mismo se pega en
//                             RevenueCat → Webhooks → Authorization header
//
// IMPORTANTE: desplegar con "Verify JWT" DESACTIVADO, porque
// RevenueCat no tiene sesión de Supabase. La función valida por su
// cuenta el secreto del webhook o el token del usuario.
// ============================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
}

// Planes aprobados (20 dic 2026). La clave es el ID de la suscripción en Google
// Play Console (Monetizar → Suscripciones) y también el valor de
// plan_actual en usuarios_planes.
const PLANES: Record<string, { horas: number }> = {
  premium_mensual: { horas: 12 },
  premium_anual: { horas: 100 },
  super_premium_mensual: { horas: 60 },
  super_premium_anual: { horas: 400 },
}

function respuesta(cuerpo: unknown, status = 200): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  })
}

function fechaMs(valor: unknown): number {
  if (typeof valor !== "string" || !valor) return 0
  const ms = Date.parse(valor)
  return Number.isNaN(ms) ? 0 : ms
}

type Suscripcion = {
  expires_date?: string | null
  grace_period_expires_date?: string | null
  purchase_date?: string | null
  unsubscribe_detected_at?: string | null
  refunded_at?: string | null
}

// Elige la suscripción activa (la comprada más recientemente, si hay
// varias) entre las que RevenueCat informa para este usuario.
function suscripcionActiva(subs: Record<string, Suscripcion>) {
  const ahora = Date.now()
  let mejor:
    | { producto: string; plan: string; compra: number; vence: number; s: Suscripcion }
    | null = null

  for (const [producto, s] of Object.entries(subs)) {
    // En Google Play el producto puede venir como "suscripcion:planbase".
    const plan = producto.split(":")[0]
    if (!PLANES[plan]) continue
    if (s.refunded_at) continue

    const vence = Math.max(fechaMs(s.expires_date), fechaMs(s.grace_period_expires_date))
    if (vence <= ahora) continue

    const compra = fechaMs(s.purchase_date)
    if (!mejor || compra > mejor.compra) {
      mejor = { producto, plan, compra, vence, s }
    }
  }
  return mejor
}

async function sincronizarUsuario(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  usuarioId: string,
  claveRevenueCat: string,
) {
  const r = await fetch(
    `https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(usuarioId)}`,
    { headers: { Authorization: `Bearer ${claveRevenueCat}` } },
  )
  if (!r.ok) {
    throw new Error(`RevenueCat respondió ${r.status}: ${(await r.text()).slice(0, 300)}`)
  }
  const datos = await r.json()
  const subs = (datos?.subscriber?.subscriptions ?? {}) as Record<string, Suscripcion>
  const activa = suscripcionActiva(subs)

  const parametros = activa
    ? {
        p_usuario_id: usuarioId,
        p_plan: activa.plan,
        p_minutos: PLANES[activa.plan].horas * 60,
        p_producto: activa.producto,
        p_periodo_inicio: new Date(activa.compra).toISOString(),
        p_vence: new Date(activa.vence).toISOString(),
        p_renueva: !activa.s.unsubscribe_detected_at,
      }
    : {
        p_usuario_id: usuarioId,
        p_plan: "free",
        p_minutos: 0,
        p_producto: null,
        p_periodo_inicio: null,
        p_vence: null,
        p_renueva: null,
      }

  const { data, error } = await supabase.rpc("aplicar_suscripcion", parametros)
  if (error) throw new Error(`aplicar_suscripcion: ${error.message}`)

  console.log(
    `[SINCRONIZAR] usuario=${usuarioId} plan=${parametros.p_plan} ` +
      `resultado=${JSON.stringify(data)}`,
  )
  return data
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders })
  }
  if (req.method !== "POST") {
    return respuesta({ error: "Método no permitido" }, 405)
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!
  const supabaseKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
  const claveRevenueCat = (Deno.env.get("REVENUECAT_SECRET_KEY") || "").trim()
  const secretoWebhook = (Deno.env.get("REVENUECAT_WEBHOOK_AUTH") || "").trim()

  if (!claveRevenueCat) {
    console.error("[SINCRONIZAR] Falta el secreto REVENUECAT_SECRET_KEY")
    return respuesta({ error: "Servidor sin configurar" }, 500)
  }

  const supabase = createClient(supabaseUrl, supabaseKey, {
    auth: { persistSession: false },
  })

  const auth = (req.headers.get("Authorization") || "").trim()
  const usuarios = new Set<string>()
  let origen = "app"

  const esWebhook =
    secretoWebhook !== "" && (auth === secretoWebhook || auth === `Bearer ${secretoWebhook}`)

  if (esWebhook) {
    origen = "webhook"
    // deno-lint-ignore no-explicit-any
    let cuerpo: any = null
    try {
      cuerpo = await req.json()
    } catch {
      return respuesta({ error: "JSON inválido" }, 400)
    }
    const evento = cuerpo?.event ?? {}
    console.log(`[WEBHOOK] tipo=${evento.type} usuario=${evento.app_user_id} entorno=${evento.environment}`)

    if (evento.type === "TEST") return respuesta({ ok: true, prueba: true })

    const candidatos: unknown[] = [
      evento.app_user_id,
      ...(Array.isArray(evento.transferred_from) ? evento.transferred_from : []),
      ...(Array.isArray(evento.transferred_to) ? evento.transferred_to : []),
    ]
    for (const id of candidatos) {
      // Los usuarios anónimos de RevenueCat no tienen fila en Supabase.
      if (typeof id === "string" && id && !id.startsWith("$RCAnonymousID")) {
        usuarios.add(id)
      }
    }
  } else {
    const token = auth.replace(/^Bearer\s+/i, "")
    if (!token) return respuesta({ error: "No autorizado" }, 401)
    const { data, error } = await supabase.auth.getUser(token)
    if (error || !data?.user?.id) return respuesta({ error: "No autorizado" }, 401)
    usuarios.add(data.user.id)
  }

  try {
    const resultados: Record<string, unknown> = {}
    for (const id of usuarios) {
      resultados[id] = await sincronizarUsuario(supabase, id, claveRevenueCat)
    }
    return respuesta({ ok: true, origen, resultados })
  } catch (e) {
    console.error(`[SINCRONIZAR FALLO] ${e instanceof Error ? e.message : e}`)
    // Un error hace que RevenueCat reintente el webhook más tarde.
    return respuesta({ error: "No se pudo sincronizar el plan" }, 500)
  }
})
