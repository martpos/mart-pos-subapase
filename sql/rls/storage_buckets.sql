-- Canonical RLS policies: storage buckets (store-logo, product-images).
-- Path convention: {store_id}/{filename} — store_id extracted from first path segment.
-- Access is tenant-scoped via can_access_store_scope.

-- ─── Bucket configuration ────────────────────────────────────────────────────

-- store-logo     : 5 MB limit, public
-- product-images : 5 MB limit, public
-- (applied via migration upsert on storage.buckets)

-- ─── product-images ───────────────────────────────────────────────────────────

drop policy if exists "tenant_select_product_images" on storage.objects;
create policy "tenant_select_product_images"
on storage.objects
as permissive
for select
to authenticated
using (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

drop policy if exists "tenant_insert_product_images" on storage.objects;
create policy "tenant_insert_product_images"
on storage.objects
as permissive
for insert
to authenticated
with check (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

drop policy if exists "tenant_update_product_images" on storage.objects;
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

drop policy if exists "tenant_delete_product_images" on storage.objects;
create policy "tenant_delete_product_images"
on storage.objects
as permissive
for delete
to authenticated
using (
  bucket_id = 'product-images'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

-- ─── store-logo ───────────────────────────────────────────────────────────────

drop policy if exists "tenant_select_store_logo" on storage.objects;
create policy "tenant_select_store_logo"
on storage.objects
as permissive
for select
to authenticated
using (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

drop policy if exists "tenant_insert_store_logo" on storage.objects;
create policy "tenant_insert_store_logo"
on storage.objects
as permissive
for insert
to authenticated
with check (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);

drop policy if exists "tenant_update_store_logo" on storage.objects;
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

drop policy if exists "tenant_delete_store_logo" on storage.objects;
create policy "tenant_delete_store_logo"
on storage.objects
as permissive
for delete
to authenticated
using (
  bucket_id = 'store-logo'
  and public.can_access_store_scope((storage.foldername(name))[1]::uuid)
);
