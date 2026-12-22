-- Speed up the Shift-wise HOTO history request and its identity lookups.
create index if not exists hoto_site_performed_at_idx
  on public.hoto_transactions (site_code, performed_at desc, id desc);

create index if not exists gc_master_valinor_normalized_idx
  on public.gc_master (upper(trim("Valinor")));

create index if not exists hhd_process_mappings_active_source_valinor_idx
  on public.hhd_process_mappings (source_tab, upper(trim(valinor_id)))
  where is_active = true;
