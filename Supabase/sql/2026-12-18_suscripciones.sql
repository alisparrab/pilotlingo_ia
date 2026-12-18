-- ============================================================
-- Pilot Lingo IA · Suscripciones (Google Play + RevenueCat)
-- Fecha: 18 de diciembre de 2026
--
-- Cómo usarlo: pegar TODO en el SQL Editor de Supabase y ejecutar.
-- Se puede ejecutar de nuevo sin error. No crea tablas nuevas:
-- solo agrega columnas a usuarios_planes y una función.
--
-- Planes aprobados (las horas viven en la Edge Function
-- sincronizar-plan, que llama a esta función):
--   premium_mensual        US$ 5,99    15 h por mes
--   premium_anual          US$ 39,99   120 h por año
--   super_premium_mensual  US$ 24,99   80 h por mes
--   super_premium_anual    US$ 199,99  650 h por año
-- ============================================================


-- PARTE 1 · Columnas para recordar la suscripción de la tienda.
--   suscripcion_producto        producto de Google Play que paga el plan
--                               (null = plan puesto a mano o Free)
--   suscripcion_periodo_inicio  inicio del periodo pagado actual; cuando
--                               cambia (renovación), se reinicia el saldo
--   suscripcion_renueva         false si la persona canceló la renovación
--   suscripcion_actualizada     última vez que se sincronizó
alter table public.usuarios_planes
  add column if not exists suscripcion_producto text,
  add column if not exists suscripcion_periodo_inicio timestamptz,
  add column if not exists suscripcion_renueva boolean,
  add column if not exists suscripcion_actualizada timestamptz;


-- PARTE 2 · Aplicar el estado de la suscripción a un usuario.
-- La llama solo la Edge Function sincronizar-plan (service_role),
-- después de preguntar a RevenueCat qué tiene pagado la persona.
--
-- - Plan pagado con periodo nuevo (compra, renovación o cambio de
--   plan): pone el plan, la bolsa de minutos completa, consumo en 0
--   y la fecha de vencimiento.
-- - Mismo periodo: solo actualiza vencimiento y renovación.
-- - Sin suscripción activa ('free'): vuelve a Free SOLO si el plan
--   vino de una compra. Un plan puesto a mano no se toca.
create or replace function public.aplicar_suscripcion(
  p_usuario_id text,
  p_plan text,
  p_minutos numeric,
  p_producto text,
  p_periodo_inicio timestamptz,
  p_vence timestamptz,
  p_renueva boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.usuarios_planes%rowtype;
begin
  select * into v
  from public.usuarios_planes
  where usuario_id = p_usuario_id
  for update;

  if not found then
    return jsonb_build_object('codigo', 'PLAN_NO_ENCONTRADO');
  end if;

  -- Sin suscripción activa
  if p_plan = 'free' then
    if coalesce(v.plan_actual, 'free') = 'free' then
      return jsonb_build_object('codigo', 'SIN_CAMBIOS');
    end if;

    if v.suscripcion_producto is null then
      return jsonb_build_object('codigo', 'PLAN_MANUAL_SIN_CAMBIOS');
    end if;

    update public.usuarios_planes
    set plan_actual = 'free',
        minutos_bolsa_totales = 0,
        minutos_consumidos = 0,
        fecha_vencimiento = null,
        suscripcion_producto = null,
        suscripcion_periodo_inicio = null,
        suscripcion_renueva = null,
        suscripcion_actualizada = now()
    where id = v.id;

    return jsonb_build_object('codigo', 'PASO_A_FREE');
  end if;

  -- Periodo nuevo: compra, renovación o cambio de plan
  if v.plan_actual is distinct from p_plan
     or v.suscripcion_periodo_inicio is distinct from p_periodo_inicio then
    update public.usuarios_planes
    set plan_actual = p_plan,
        minutos_bolsa_totales = p_minutos,
        minutos_consumidos = 0,
        fecha_vencimiento = p_vence,
        suscripcion_producto = p_producto,
        suscripcion_periodo_inicio = p_periodo_inicio,
        suscripcion_renueva = p_renueva,
        suscripcion_actualizada = now()
    where id = v.id;

    return jsonb_build_object('codigo', 'PERIODO_NUEVO', 'plan_actual', p_plan);
  end if;

  -- Mismo periodo: solo datos de la suscripción
  update public.usuarios_planes
  set fecha_vencimiento = p_vence,
      suscripcion_producto = p_producto,
      suscripcion_renueva = p_renueva,
      suscripcion_actualizada = now()
  where id = v.id;

  return jsonb_build_object('codigo', 'ACTUALIZADO', 'plan_actual', p_plan);
end;
$$;

-- Solo la Edge Function (service_role) puede llamarla.
revoke all on function public.aplicar_suscripcion(text, text, numeric, text, timestamptz, timestamptz, boolean)
  from public, anon, authenticated;
grant execute on function public.aplicar_suscripcion(text, text, numeric, text, timestamptz, timestamptz, boolean)
  to service_role;


-- PARTE 3 · Comprobación (solo lectura): deben aparecer las 4 columnas.
select column_name, data_type
from information_schema.columns
where table_schema = 'public'
  and table_name = 'usuarios_planes'
  and column_name like 'suscripcion_%'
order by column_name;
