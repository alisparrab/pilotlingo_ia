-- ============================================================
-- Pilot Lingo IA · Seguridad y registro de sesiones
-- Fecha: 16 de diciembre de 2026
--
-- Cómo usarlo: pegar en el SQL Editor de Supabase POR PARTES,
-- en orden. La PARTE 0 solo lee; las demás modifican.
-- Todo está escrito para poder ejecutarse de nuevo sin error.
-- ============================================================


-- ============================================================
-- PARTE 0 · DIAGNÓSTICO (solo lectura). Ejecutar primero.
-- Si alguna consulta devuelve filas, NO seguir: enviar el resultado.
-- ============================================================

-- 0.1 Usuarios con más de un plan (impide la restricción única).
select usuario_id, count(*)
from public.usuarios_planes
group by usuario_id
having count(*) > 1;

-- 0.2 Planes sin usuario (impide marcar usuario_id como obligatorio).
select id, created_at
from public.usuarios_planes
where usuario_id is null;


-- ============================================================
-- PARTE 1 · PERMISOS
-- La app solo puede LEER su propio plan. El plan lo crea el
-- trigger on_auth_user_created y el saldo solo lo cambia la
-- Edge Function procesar-audio (service_role).
-- ============================================================

-- 1.1 Quitar permisos que la app no usa.
revoke truncate, references, trigger
  on public.usuarios_planes, public.documentos_usuario, public.historial_sesiones
  from anon, authenticated;

-- 1.2 La app ya no crea el plan: quitar INSERT y su política.
revoke insert on public.usuarios_planes from authenticated;
drop policy if exists usuarios_crean_su_plan on public.usuarios_planes;

-- 1.3 Activar RLS en las tablas que no lo tenían. Sin políticas,
-- la app no puede leerlas ni escribirlas; la Edge Function sí.
alter table public.documentos_usuario enable row level security;
alter table public.historial_sesiones enable row level security;

-- 1.4 La función del trigger es SECURITY DEFINER: fijar su
-- search_path, como recomienda Supabase. No cambia lo que hace.
alter function public.crear_plan_inicial_usuario() set search_path = '';


-- ============================================================
-- PARTE 2 · UN PLAN POR USUARIO (solo si la PARTE 0 no devolvió filas)
-- ============================================================

alter table public.usuarios_planes alter column usuario_id set not null;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'usuarios_planes_usuario_id_key'
  ) then
    alter table public.usuarios_planes
      add constraint usuarios_planes_usuario_id_key unique (usuario_id);
  end if;
end $$;


-- ============================================================
-- PARTE 3 · REGISTRO DE LA SESIÓN EN EL SERVIDOR
-- Dos columnas nuevas en usuarios_planes:
--   sesion_inicio         cuándo empezó la sesión en curso
--   sesion_cobrado_hasta  hasta qué momento ya se descontó tiempo
-- Sin sesión en curso, ambas quedan en null.
-- ============================================================

alter table public.usuarios_planes
  add column if not exists sesion_inicio timestamptz,
  add column if not exists sesion_cobrado_hasta timestamptz;


-- 3.1 Iniciar una sesión.
-- Free: exige sesiones_free_restantes > 0 y descuenta 1.
-- Pago: exige plan vigente y minutos disponibles.
-- Si había una sesión abierta (app cerrada a la fuerza), se
-- reemplaza sin cobrar más de lo ya cobrado.
create or replace function public.iniciar_sesion_copiloto(p_usuario_id text)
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

  if coalesce(v.plan_actual, 'free') = 'free' then
    if coalesce(v.sesiones_free_restantes, 0) <= 0 then
      return jsonb_build_object('codigo', 'SIN_SALDO');
    end if;

    update public.usuarios_planes
    set sesiones_free_restantes = sesiones_free_restantes - 1,
        sesion_inicio = now(),
        sesion_cobrado_hasta = now()
    where id = v.id;

    return jsonb_build_object(
      'codigo', 'OK',
      'plan_actual', 'free',
      'sesiones_free_restantes', v.sesiones_free_restantes - 1
    );
  end if;

  if v.fecha_vencimiento is not null and v.fecha_vencimiento < now() then
    return jsonb_build_object('codigo', 'PLAN_VENCIDO');
  end if;

  if coalesce(v.minutos_consumidos, 0) >= coalesce(v.minutos_bolsa_totales, 0) then
    return jsonb_build_object('codigo', 'SIN_SALDO');
  end if;

  update public.usuarios_planes
  set sesion_inicio = now(),
      sesion_cobrado_hasta = now()
  where id = v.id;

  return jsonb_build_object(
    'codigo', 'OK',
    'plan_actual', v.plan_actual,
    'minutos_restantes',
      coalesce(v.minutos_bolsa_totales, 0) - coalesce(v.minutos_consumidos, 0)
  );
end;
$$;


-- 3.2 Cobrar el tiempo transcurrido de la sesión (reloj).
-- Se llama con cada fragmento de audio y al finalizar.
-- Pago: suma a minutos_consumidos los minutos (con 2 decimales)
--   transcurridos desde sesion_cobrado_hasta. El resto de redondeo
--   no se pierde: sesion_cobrado_hasta avanza solo lo cobrado.
-- Free: no descuenta minutos; controla el límite de 20 minutos
--   (1.200 s, más 60 s de margen para el audio que aún se procesa).
-- p_finalizar = true cierra la sesión después de cobrar.
create or replace function public.cobrar_tiempo_sesion(
  p_usuario_id text,
  p_finalizar boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.usuarios_planes%rowtype;
  v_ahora timestamptz := now();
  v_segundos_sesion numeric;
  v_minutos numeric;
  v_consumidos numeric;
  v_bolsa numeric;
  v_codigo text := 'OK';
begin
  select * into v
  from public.usuarios_planes
  where usuario_id = p_usuario_id
  for update;

  if not found then
    return jsonb_build_object('codigo', 'PLAN_NO_ENCONTRADO');
  end if;

  if v.sesion_inicio is null or v.sesion_cobrado_hasta is null then
    return jsonb_build_object('codigo', 'SIN_SESION');
  end if;

  v_segundos_sesion := extract(epoch from (v_ahora - v.sesion_inicio));

  -- Plan Free
  if coalesce(v.plan_actual, 'free') = 'free' then
    if v_segundos_sesion > 1260 then
      v_codigo := 'LIMITE_SESION_FREE_20MIN';
    end if;

    if p_finalizar or v_codigo <> 'OK' then
      update public.usuarios_planes
      set sesion_inicio = null, sesion_cobrado_hasta = null
      where id = v.id;
    else
      update public.usuarios_planes
      set sesion_cobrado_hasta = v_ahora
      where id = v.id;
    end if;

    return jsonb_build_object(
      'codigo', v_codigo,
      'segundos_sesion', round(v_segundos_sesion, 1)
    );
  end if;

  -- Planes de pago
  v_minutos := round(floor(
    extract(epoch from (v_ahora - v.sesion_cobrado_hasta)) / 60.0 * 100
  ) / 100, 2);
  v_bolsa := coalesce(v.minutos_bolsa_totales, 0);
  v_consumidos := least(coalesce(v.minutos_consumidos, 0) + v_minutos, v_bolsa);

  if v_consumidos >= v_bolsa then
    v_codigo := 'SIN_SALDO';
  elsif v.fecha_vencimiento is not null and v.fecha_vencimiento < v_ahora then
    v_codigo := 'PLAN_VENCIDO';
  end if;

  if p_finalizar or v_codigo <> 'OK' then
    update public.usuarios_planes
    set minutos_consumidos = v_consumidos,
        sesion_inicio = null,
        sesion_cobrado_hasta = null
    where id = v.id;
  else
    update public.usuarios_planes
    set minutos_consumidos = v_consumidos,
        sesion_cobrado_hasta = v.sesion_cobrado_hasta + make_interval(secs => v_minutos * 60)
    where id = v.id;
  end if;

  return jsonb_build_object(
    'codigo', v_codigo,
    'segundos_sesion', round(v_segundos_sesion, 1),
    'minutos_cobrados', v_minutos,
    'minutos_restantes', v_bolsa - v_consumidos
  );
end;
$$;

-- 3.3 Solo la Edge Function (service_role) puede llamar estas funciones.
revoke all on function public.iniciar_sesion_copiloto(text) from public, anon, authenticated;
revoke all on function public.cobrar_tiempo_sesion(text, boolean) from public, anon, authenticated;
grant execute on function public.iniciar_sesion_copiloto(text) to service_role;
grant execute on function public.cobrar_tiempo_sesion(text, boolean) to service_role;


-- ============================================================
-- PARTE 4 · VERIFICACIÓN (solo lectura)
-- ============================================================

-- Debe mostrar solo la política usuarios_consultan_su_plan.
select tablename, policyname, cmd from pg_policies where schemaname = 'public';

-- authenticated debe tener solo SELECT sobre usuarios_planes.
select grantee, table_name, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('anon', 'authenticated');

-- Debe mostrar las dos columnas nuevas.
select column_name, data_type
from information_schema.columns
where table_schema = 'public' and table_name = 'usuarios_planes'
  and column_name in ('sesion_inicio', 'sesion_cobrado_hasta');
