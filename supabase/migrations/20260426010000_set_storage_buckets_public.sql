-- Make store-logo and product-images buckets public so the frontend
-- can serve images via the /object/public/ endpoint without authentication.

update storage.buckets
set public = true
where id in ('store-logo', 'product-images');
