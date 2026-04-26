-- Create/configure storage buckets with file size limits and tenant-scoped RLS.
-- Path convention: {store_id}/{filename} — store_id is the first path segment.
-- store-logo  limit: 5 MB
-- product-images limit: 5 MB

-- ─── Buckets ────────────────────────────────────────────────────────────────

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  (
    'store-logo',
    'store-logo',
    false,
    5242880,  -- 5 MB
    array['image/jpeg', 'image/png', 'image/webp', 'image/svg+xml']
  ),
  (
    'product-images',
    'product-images',
    false,
    5242880,  -- 5 MB
    array['image/jpeg', 'image/png', 'image/webp']
  )
on conflict (id) do update set
  file_size_limit    = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types,
  public             = excluded.public;

-- ─── Drop legacy permissive policies ────────────────────────────────────────

drop policy if exists "Allow authenticated users to delete product images" on storage.objects;
drop policy if exists "Allow authenticated users to read product images"   on storage.objects;
drop policy if exists "Allow authenticated users to update product images" on storage.objects;
drop policy if exists "Allow authenticated users to upload product images" on storage.objects;
drop policy if exists "Delete store logos"  on storage.objects;
drop policy if exists "Read store logos"    on storage.objects;
drop policy if exists "Update store logos"  on storage.objects;
drop policy if exists "Upload store logos"  on storage.objects;

-- Also drop any previously created tenant-scoped policies so this migration is idempotent.
drop policy if exists "tenant_select_product_images" on storage.objects;
drop policy if exists "tenant_insert_product_images" on storage.objects;
drop policy if exists "tenant_update_product_images" on storage.objects;
drop policy if exists "tenant_delete_product_images" on storage.objects;
drop policy if exists "tenant_select_store_logo"     on storage.objects;
drop policy if exists "tenant_insert_store_logo"     on storage.objects;
drop policy if exists "tenant_update_store_logo"     on storage.objects;
drop policy if exists "tenant_delete_store_logo"     on storage.objects;

-- ─── product-images policies ─────────────────────────────────────────────────

create policy "tenant_select_product_images"
on storage.objects
as permissive
for select
to authenticated
using (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_insert_product_images"
on storage.objects
as permissive
for insert
to authenticated
with check (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_update_product_images"
on storage.objects
as permissive
for update
to authenticated
using (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
)
with check (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_delete_product_images"
on storage.objects
as permissive
for delete
to authenticated
using (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

-- ─── store-logo policies ──────────────────────────────────────────────────────

create policy "tenant_select_store_logo"
on storage.objects
as permissive
for select
to authenticated
using (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_insert_store_logo"
on storage.objects
as permissive
for insert
to authenticated
with check (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_update_store_logo"
on storage.objects
as permissive
for update
to authenticated
using (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
)
with check (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

create policy "tenant_delete_store_logo"
on storage.objects
as permissive
for delete
to authenticated
using (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);
