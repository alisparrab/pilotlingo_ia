// ============================================================
// Pilot Lingo IA · eliminar-cuenta
//
// Borra la cuenta de la persona que la pide (Google Play exige que se
// pueda eliminar la cuenta desde la app):
//   1. sus filas en usuarios_planes, historial_sesiones y
//      documentos_usuario;
//   2. su usuario de Supabase Auth.
//
// Solo puede borrarse a sí misma: el usuario sale del token de sesión,
// nunca del cuerpo de la petición.
//
// La suscripción de Google Play NO se cancela aquí: la persona debe
// cancelarla en Play Store (la app se lo avisa antes de borrar).
//
// Se despliega con "Verify JWT" ACTIVADO (como procesar-audio).
// Usa los secretos automáticos SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY.
// ============================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
}

function respuesta(cuerpo: unknown, status = 200): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  })
}

const TABLAS = ["historial_sesiones", "documentos_usuario", "usuarios_planes"]
// Tablas que pueden no existir todavía (su SQL se ejecuta aparte).
const TABLAS_OPCIONALES = ["reportes_ia", "compras_horas"]

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders })
  }
  if (req.method !== "POST") {
    return respuesta({ error: "Método no permitido" }, 405)
  }

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false } },
  )

  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "").trim()
  if (!token) return respuesta({ error: "No autorizado" }, 401)

  const { data, error } = await supabase.auth.getUser(token)
  const usuarioId = data?.user?.id
  if (error || !usuarioId) return respuesta({ error: "No autorizado" }, 401)

  // 1. Datos de la persona en las tablas de la app.
  for (const tabla of TABLAS) {
    const { error: errorTabla } = await supabase.from(tabla).delete().eq("usuario_id", usuarioId)
    if (errorTabla) {
      console.error(`[ELIMINAR] ${tabla}: ${errorTabla.message}`)
      return respuesta({ error: "No se pudieron borrar tus datos", codigo: "ERROR_DATOS" }, 500)
    }
  }

  for (const tabla of TABLAS_OPCIONALES) {
    const { error: errorTabla } = await supabase.from(tabla).delete().eq("usuario_id", usuarioId)
    if (errorTabla) console.warn(`[ELIMINAR] ${tabla} (se omite): ${errorTabla.message}`)
  }

  // 2. El usuario de Supabase Auth.
  const { error: errorAuth } = await supabase.auth.admin.deleteUser(usuarioId)
  if (errorAuth) {
    console.error(`[ELIMINAR] auth: ${errorAuth.message}`)
    return respuesta({ error: "No se pudo borrar la cuenta", codigo: "ERROR_AUTH" }, 500)
  }

  console.log(`[ELIMINAR] cuenta borrada usuario=${usuarioId}`)
  return respuesta({ ok: true })
})
