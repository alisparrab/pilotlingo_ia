-- ============================================================
-- Pilot Lingo IA · Reportes de respuestas de la IA
-- Fecha: 28 de diciembre de 2026
--
-- Google Play exige que, en una app con IA, la persona pueda
-- reportar una respuesta inadecuada sin salir de la app. Cada
-- reporte se guarda aquí. Para verlos: Supabase → Table Editor →
-- reportes_ia.
--
-- Cómo usarlo: copiar TODO y pegarlo en SQL Editor → Run.
-- Se puede ejecutar de nuevo sin error.
-- ============================================================

create table if not exists public.reportes_ia (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  usuario_id text not null,
  origen text not null,          -- 'en_vivo' o 'ensayo'
  motivo text not null,
  comentario text,
  contenido jsonb,               -- la respuesta reportada
  revisado boolean not null default false
);

alter table public.reportes_ia enable row level security;

-- La app solo puede CREAR reportes a su nombre; no puede leerlos,
-- cambiarlos ni borrarlos.
revoke all on public.reportes_ia from anon, authenticated;
grant insert on public.reportes_ia to authenticated;

drop policy if exists "crear reporte propio" on public.reportes_ia;
create policy "crear reporte propio"
  on public.reportes_ia
  for insert
  to authenticated
  with check (usuario_id = (select auth.uid())::text);

-- Revisión (solo lectura): últimos reportes.
select created_at, origen, motivo, comentario
from public.reportes_ia
order by created_at desc
limit 20;
