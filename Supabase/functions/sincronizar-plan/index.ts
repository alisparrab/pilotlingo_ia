// ============================================================
// Pilot Lingo IA · sincronizar-plan
//
// Suma a usuarios_planes las horas que la persona compró en Google
// Play. Los paquetes son de PAGO ÚNICO (productos integrados, no
// suscripciones): cada compra suma sus horas y las horas no vencen.
// La fuente de verdad es RevenueCat: esta función le pregunta qué
// compras tiene la persona y suma cada una UNA sola vez con la
// función SQL acreditar_compra_horas.
//
// La llaman dos:
//   1. RevenueCat (webhook) en cada compra. Se reconoce por el
//      secreto REVENUECAT_WEBHOOK_AUTH.
//   2. La app, justo después de comprar o al tocar "Revisar compras",
//      con la sesión del usuario (Authorization: Bearer <token>).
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

// Paquetes aprobados (25 dic 2026), de pago único. La clave es el ID del
// producto integrado en Google Play Console (Monetizar → Productos
// integrados) y también el valor de plan_actual en usuarios_planes.
const PAQUETES: Record<string, { horas: number }> = {
  premium: { horas: 10 },
  super_premium: { horas: 120 },
}

function respuesta(cuerpo: unknown, status = 200): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  })
}

type CompraUnica = {
  id?: string
  store_transaction_id?: string | null
  purchase_date?: string | null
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
  const compras = (datos?.subscriber?.non_subscriptions ?? {}) as Record<string, CompraUnica[]>

  const resultados: unknown[] = []
  for (const [productoTienda, lista] of Object.entries(compras)) {
    // En Google Play el producto puede venir como "producto:algo".
    const producto = productoTienda.split(":")[0]
    const paquete = PAQUETES[producto]
    if (!paquete || !Array.isArray(lista)) continue

    for (const compra of lista) {
      const transaccion = compra.store_transaction_id || compra.id
      if (!transaccion) continue

      const { data, error } = await supabase.rpc("acreditar_compra_horas", {
        p_usuario_id: usuarioId,
        p_transaccion: transaccion,
        p_producto: producto,
        p_minutos: paquete.horas * 60,
        p_comprado_en: compra.purchase_date ?? null,
      })
      if (error) throw new Error(`acreditar_compra_horas: ${error.message}`)
      resultados.push({ producto, transaccion, ...data })
    }
  }

  console.log(`[SINCRONIZAR] usuario=${usuarioId} resultado=${JSON.stringify(resultados)}`)
  return resultados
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
