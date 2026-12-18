-- Process mapping sync schema and authenticated sync RPC.
-- Applied to Supabase project taksjvnibcrqiyyplwwb.

alter table public.hhd_process_mappings
  add column if not exists is_active boolean not null default true,
  add column if not exists effective_from timestamptz not null default now(),
  add column if not exists last_synced_at timestamptz,
  add column if not exists source_hash text;

create table if not exists public.hhd_process_mapping_sync_credentials (
  id smallint primary key default 1 check (id = 1),
  token_sha256 text not null,
  updated_at timestamptz not null default now()
);
insert into public.hhd_process_mapping_sync_credentials(id, token_sha256)
values (1, '61c5d8eab4e3a41ea51cfc0691c7c78fb0656a151690b09f8177a58385a488cd')
on conflict (id) do update set token_sha256 = excluded.token_sha256, updated_at = now();

create table if not exists public.hhd_process_mapping_history (
  id uuid primary key default gen_random_uuid(),
  mapping_id uuid,
  source_tab text not null,
  valinor_id text not null,
  old_department text,
  new_department text,
  old_name text,
  new_name text,
  old_central_status text,
  new_central_status text,
  change_type text not null,
  source_row_number integer,
  changed_at timestamptz not null default now(),
  sync_batch_id uuid
);
create index if not exists hhd_process_mapping_history_valinor_idx
  on public.hhd_process_mapping_history(source_tab, upper(trim(valinor_id)), changed_at desc);
alter table public.hhd_process_mapping_history enable row level security;

-- The full function body is maintained in the deployed migration history.
-- Function: public.hhd_sync_process_mappings(text, jsonb)
-- Validates the one-time token, rejects duplicate/blank Valinor IDs,
-- upserts the current map, audits changes, and deactivates removed rows.
