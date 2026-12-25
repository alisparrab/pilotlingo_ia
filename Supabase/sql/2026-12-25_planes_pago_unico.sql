-- ============================================================
-- Pilot Lingo IA · Planes nuevos (25 de diciembre de 2026)
--   Free:          4 sesiones de 20 minutos
--   Premium:       US$ 5,99  · 10 horas  · pago único
--   Super Premium: US$ 59,90 · 120 horas · pago único
-- Las horas compradas se suman al saldo y no vencen.
--
-- Cómo usarlo: copiar TODO este texto y pegarlo en Supabase →
-- SQL Editor → Run. Se puede ejecutar de nuevo sin error.
--
-- El límite de 20 minutos por sesión ya existe (cobrar_tiempo_sesion).
-- PARTE 1: Free pasa de 5 a 4 sesiones.
-- PARTE 2: compras de horas (tabla de compras + función que las suma).
-- ============================================================

-- ============================================================
-- PARTE 1 · PLAN FREE
-- ============================================================

-- 1.1 Cuentas nuevas: empiezan con 4 sesiones gratis.
alter table public.usuarios_planes
  alter column sesiones_free_restantes set default 4;

create or replace function public.crear_plan_inicial_usuario()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.usuarios_planes where usuario_id = new.id::text
  ) then
    insert into public.usuarios_planes (
      usuario_id, plan_actual, sesiones_free_restantes,
      minutos_bolsa_totales, minutos_consumidos
    )
    values (new.id::text, 'free', 4, 0, 0);
  end if;
  return new;
end;
$$;

-- 1.2 Cuentas Free que ya existen: máximo 4 sesiones restantes.
update public.usuarios_planes
set sesiones_free_restantes = 4
where coalesce(plan_actual, 'free') = 'free'
  and sesiones_free_restantes > 4;


-- ============================================================
-- PARTE 2 · COMPRAS DE HORAS (pago único)
-- ============================================================

-- 2.1 Una fila por compra de Google Play. Sirve para no sumar dos
-- veces la misma compra (el aviso de RevenueCat y la app pueden
-- llegar los dos) y como historial de compras.
create table if not exists public.compras_horas (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  usuario_id text not null,
  transaccion_id text not null unique,
  producto text not null,
  minutos numeric(10,2) not null,
  comprado_en timestamptz
);

create index if not exists compras_horas_usuario_idx
  on public.compras_horas (usuario_id);

-- Solo la Edge Function (service_role) la usa.
alter table public.compras_horas enable row level security;
revoke all on public.compras_horas from anon, authenticated;

-- 2.2 Sumar una compra al saldo. Si la compra ya estaba sumada, no
-- hace nada. El plan pasa a ser el del paquete comprado (Super
-- Premium no baja a Premium si después compra el paquete chico).
create or replace function public.acreditar_compra_horas(
  p_usuario_id text,
  p_transaccion text,
  p_producto text,
  p_minutos numeric,
  p_comprado_en timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.usuarios_planes%rowtype;
  v_insertadas int;
  v_plan text;
begin
  select * into v
  from public.usuarios_planes
  where usuario_id = p_usuario_id
  for update;

  if not found then
    return jsonb_build_object('codigo', 'PLAN_NO_ENCONTRADO');
  end if;

  insert into public.compras_horas (
    usuario_id, transaccion_id, producto, minutos, comprado_en
  )
  values (p_usuario_id, p_transaccion, p_producto, p_minutos, p_comprado_en)
  on conflict (transaccion_id) do nothing;

  get diagnostics v_insertadas = row_count;
  if v_insertadas = 0 then
    return jsonb_build_object('codigo', 'YA_SUMADA');
  end if;

  v_plan := case
    when v.plan_actual = 'super_premium' then 'super_premium'
    else p_producto
  end;

  update public.usuarios_planes
  set plan_actual = v_plan,
      minutos_bolsa_totales = coalesce(minutos_bolsa_totales, 0) + p_minutos,
      minutos_consumidos = coalesce(minutos_consumidos, 0),
      fecha_vencimiento = null,
      suscripcion_producto = p_producto,
      suscripcion_actualizada = now()
  where id = v.id;

  return jsonb_build_object(
    'codigo', 'SUMADA',
    'plan_actual', v_plan,
    'minutos_restantes',
      coalesce(v.minutos_bolsa_totales, 0) + p_minutos
      - coalesce(v.minutos_consumidos, 0)
  );
end;
$$;

revoke all on function public.acreditar_compra_horas(text, text, text, numeric, timestamptz)
  from public, anon, authenticated;
grant execute on function public.acreditar_compra_horas(text, text, text, numeric, timestamptz)
  to service_role;


-- ============================================================
-- PARTE 3 · REVISIÓN (solo lectura)
-- Las cuentas Free deben mostrar 4 sesiones o menos.
-- ============================================================
select usuario_id, plan_actual, sesiones_free_restantes,
       minutos_bolsa_totales, minutos_consumidos
from public.usuarios_planes
order by plan_actual;
