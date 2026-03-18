-- =====================================================
-- STARTER (TEST) UPSERT
-- =====================================================
insert into public.billing_tiers (
  code,
  name,
  description,
  billing_interval,
  entitlements,
  pricing_matrix,
  stripe_config,
  is_contact_sales,
  is_active
)
values (
  'starter',
  'Starter',
  'Plan gratuito básico',
  'year',
  '{
    "limits": {
      "stores": 1,
      "registers": 1,
      "employees": 1,
      "categories": 5,
      "products": 50,
      "customers": 5,
      "sales_per_month": 500
    },
    "features": {
      "employee_photos": false,
      "product_image_gallery": false
    }
  }'::jsonb,
  '{
    "US": { "currency": "USD", "list": 0 },
    "CO": { "currency": "COP", "list": 0 }
  }'::jsonb,
  '{
    "test": {
      "product_id": "prod_TzI7EbHVaxxbvw",
      "price_id": "price_1T1JXARr4w2Na2gnY8WhBMSf"
    },
    "live": {
      "product_id": "prod_UAmDRpouWUWyhe",
      "price_id": "price_1TCQf6Rr4w2Na2gnNugbiLL4"
    }
  }'::jsonb,
  false,
  true
)
on conflict (code) do update
set
  name = excluded.name,
  description = excluded.description,
  entitlements = excluded.entitlements,
  pricing_matrix = excluded.pricing_matrix,
  stripe_config = excluded.stripe_config,
  is_contact_sales = excluded.is_contact_sales,
  is_active = excluded.is_active,
  updated_at = now();



-- =====================================================
-- BUSINESS (TEST) UPSERT
-- =====================================================
insert into public.billing_tiers (
  code,
  name,
  description,
  billing_interval,
  entitlements,
  pricing_matrix,
  stripe_config,
  is_contact_sales,
  is_active
)
values (
  'business',
  'Business',
  'Plan recomendado para la mayoría de negocios',
  'year',
  '{
    "limits": {
      "stores": 1,
      "registers": 10,
      "employees": 25,
      "customers": null,
      "categories": null,
      "products": null,
      "sales_per_month": null
    },
    "features": {
      "employee_photos": true,
      "product_image_gallery": true
    }
  }'::jsonb,
  '{
    "US": { "currency": "USD", "list": 249, "promo": 199, "promo_pct": 20 },
    "CO": { "currency": "COP", "list": 999000 }
  }'::jsonb,
  '{
    "test": {
      "product_id": "prod_TzIBQhf027LmGS",
      "price_id": "price_1T1JbCRr4w2Na2gn4awUTqOB"
    },
    "live": {
      "product_id": "prod_UAmDbEJEgWPtAM",
      "price_id": "price_1TCQf2Rr4w2Na2gnUEZjc2Cv"
    }
  }'::jsonb,
  true,
  true
)
on conflict (code) do update
set
  name = excluded.name,
  description = excluded.description,
  entitlements = excluded.entitlements,
  pricing_matrix = excluded.pricing_matrix,
  stripe_config = excluded.stripe_config,
  is_contact_sales = excluded.is_contact_sales,
  is_active = excluded.is_active,
  updated_at = now();



-- =====================================================
-- ENTERPRISE (TEST) UPSERT
-- =====================================================
insert into public.billing_tiers (
  code,
  name,
  description,
  billing_interval,
  entitlements,
  pricing_matrix,
  stripe_config,
  is_contact_sales,
  is_active
)
values (
  'enterprise',
  'Enterprise',
  'Plan personalizado para múltiples tiendas y necesidades avanzadas',
  'year',
  '{
    "limits": {
      "stores": 3,
      "customers": null,
      "registers": null,
      "employees": null,
      "categories": null,
      "products": null,
      "sales_per_month": null
    },
    "features": {
      "employee_photos": true,
      "product_image_gallery": true
    },
    "custom": true
  }'::jsonb,
  '{
    "US": { "currency": "USD", "list": 700 },
    "CO": { "currency": "COP", "list": 2600000 }
  }'::jsonb,
  '{
    "test": {
      "product_id": "prod_TzICatoSn6fkEN",
      "price_id": "price_1T1Jc5Rr4w2Na2gnSesgvzsm"
    },
    "live": {
      "product_id": "prod_UAmDHZBDstsvsj",
      "price_id": "price_1TCQeyRr4w2Na2gnjJO1dWFR"
    }
  }'::jsonb,
  true,
  true
)
on conflict (code) do update
set
  name = excluded.name,
  description = excluded.description,
  entitlements = excluded.entitlements,
  pricing_matrix = excluded.pricing_matrix,
  stripe_config = excluded.stripe_config,
  is_contact_sales = excluded.is_contact_sales,
  is_active = excluded.is_active,
  updated_at = now();
