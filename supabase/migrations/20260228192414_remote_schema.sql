

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "app";


ALTER SCHEMA "app" OWNER TO "postgres";


CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";






COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_graphql" WITH SCHEMA "graphql";






CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE TYPE "public"."cash_session_status" AS ENUM (
    'open',
    'closed'
);


ALTER TYPE "public"."cash_session_status" OWNER TO "postgres";


CREATE TYPE "public"."employee_role" AS ENUM (
    'owner',
    'admin',
    'cashier'
);


ALTER TYPE "public"."employee_role" OWNER TO "postgres";


CREATE TYPE "public"."invitation_status" AS ENUM (
    'pending',
    'accepted'
);


ALTER TYPE "public"."invitation_status" OWNER TO "postgres";


CREATE TYPE "public"."movement_type" AS ENUM (
    'in',
    'out',
    'adjust'
);


ALTER TYPE "public"."movement_type" OWNER TO "postgres";


CREATE TYPE "public"."payment_method" AS ENUM (
    'cash',
    'card',
    'mixed'
);


ALTER TYPE "public"."payment_method" OWNER TO "postgres";


CREATE TYPE "public"."product_status" AS ENUM (
    'active',
    'inactive'
);


ALTER TYPE "public"."product_status" OWNER TO "postgres";


CREATE TYPE "public"."sale_status" AS ENUM (
    'draft',
    'completed',
    'canceled',
    'returned'
);


ALTER TYPE "public"."sale_status" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric DEFAULT NULL::numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_emp employees;
  v_id uuid;
begin
  select * into v_emp from app.current_employee();
  if v_emp.id is null or v_emp.store_id <> p_store then
    raise exception 'Not allowed: different store';
  end if;
  if not (v_emp.role = 'owner' or v_emp.role = 'admin') then
    raise exception 'Only owner/admin can add stock';
  end if;

  insert into stock_movements (store_id, product_id, type, quantity, unit_cost, reason, created_by)
  values (p_store, p_product, 'in', p_qty, p_cost, 'manual_add', v_emp.id)
  returning id into v_id;
  return v_id;
end;
$$;


ALTER FUNCTION "app"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."apply_stock_movement"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  -- Asegurar que el producto tenga un registro en stock_items
  insert into stock_items (store_id, product_id, on_hand)
  values (new.store_id, new.product_id, 0)
  on conflict (store_id, product_id) do nothing;

  -- Aplicar movimiento según el tipo
  if new.type = 'in' then
    update stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
      where store_id = new.store_id
        and product_id = new.product_id;
  elsif new.type = 'out' then
    update stock_items
      set on_hand = on_hand - new.quantity,
          updated_at = now()
      where store_id = new.store_id
        and product_id = new.product_id;
  elsif new.type = 'adjust' then
    update stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
      where store_id = new.store_id
        and product_id = new.product_id;
  end if;

  return new;
end;
$$;


ALTER FUNCTION "app"."apply_stock_movement"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."cancel_sale"("p_sale_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_sale sales;
begin
  select * into v_sale from sales where id = p_sale_id;
  if v_sale.id is null then
    raise exception 'Sale not found';
  end if;

  if not ( app.is_owner(v_sale.business_id) or app.is_admin_in_store(v_sale.store_id) ) then
    raise exception 'Only owner/admin can cancel sales';
  end if;

  if v_sale.status = 'canceled' then
    return;
  end if;

  update sales set status = 'canceled' where id = p_sale_id;

  -- restituir stock (movimiento adjust con +qty)
  insert into stock_movements (store_id, product_id, type, quantity, reason, ref_table, ref_id, created_by)
  select si.store_id, si.product_id, 'adjust', si.quantity, 'sale_cancel', 'sales', p_sale_id, v_sale.employee_id
  from sale_items si
  where si.sale_id = p_sale_id;
end;
$$;


ALTER FUNCTION "app"."cancel_sale"("p_sale_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_store uuid;
  v_emp employees;
begin
  select store_id into v_store from cash_sessions where id = p_session_id and status = 'open';
  if v_store is null then
    raise exception 'Session not found or already closed';
  end if;

  select * into v_emp from app.current_employee();
  if v_emp.id is null or v_emp.store_id <> v_store then
    raise exception 'You are not an employee of this store';
  end if;

  update cash_sessions
     set status = 'closed',
         closing_cash = coalesce(p_closing_cash,0),
         closed_at = now(),
         closed_by_employee_id = v_emp.id
   where id = p_session_id;
end;
$$;


ALTER FUNCTION "app"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."create_business"("p_business_name" "text", "p_store_name" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- No tener otro business
  select exists(select 1 from business b where b.auth_user_id = v_uid) into v_exists_business;
  if v_exists_business then
    raise exception 'User already owns a business';
  end if;

  -- No ser empleado activo de ningún business
  select exists(select 1 from employees e where e.auth_user_id = v_uid and e.is_active = true)
    into v_exists_employee;
  if v_exists_employee then
    raise exception 'User is already an employee of a business';
  end if;

  -- Crear business (USD y 0% por defecto se aplican en store)
  insert into business (auth_user_id, name)
  values (v_uid, coalesce(p_business_name,'My Business'))
  returning id into v_business_id;

  -- Store principal
  insert into stores (business_id, name, default_tax, currency_code, country, is_active)
  values (v_business_id, coalesce(p_store_name,'Main Store'), 0.00, 'USD', 'US', true)
  returning id into v_store_id;

  -- Owner employee
  insert into employees (store_id, business_id, auth_user_id, full_name, role, is_active)
  values (v_store_id, v_business_id, v_uid, 'Owner', 'owner', true)
  returning id into v_employee_id;

  -- Caja inicial
  insert into cash_registers (store_id, name, is_active)
  values (v_store_id, 'Main Register', true)
  returning id into v_register_id;

  return v_business_id;
end;
$$;


ALTER FUNCTION "app"."create_business"("p_business_name" "text", "p_store_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_emp employees;
  v_sess record;
  v_sale uuid;
  v_business uuid;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
begin
  -- Validar empleado del store
  select * into v_emp from app.current_employee();
  if v_emp.id is null or v_emp.store_id <> p_store_id or v_emp.is_active = false then
    raise exception 'Not allowed';
  end if;

  -- Sesión abierta y caja pertenece al store
  select s.id as id, s.status, s.store_id, s.cash_register_id
    into v_sess
  from cash_sessions s
  where s.id = p_cash_session_id and s.status = 'open';
  if v_sess.id is null or v_sess.store_id <> p_store_id then
    raise exception 'Cash session not open in this store';
  end if;

  -- Business del store
  select business_id into v_business from stores where id = p_store_id;

  -- Calcular totales e insertar venta
  for v_item in select * from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) loop
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);
    v_pname := nullif(v_item->>'name','');

    if v_qty <= 0 then
      raise exception 'Invalid qty';
    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  insert into sales (
    business_id, store_id, cash_register_id, cash_session_id, employee_id,
    status, subtotal, discount_total, tax_total, grand_total,
    currency_code, payment_method, payment_amount, paid_at
  ) values (
    v_business, p_store_id, v_sess.cash_register_id, p_cash_session_id, v_emp.id,
    'completed', v_subtotal, v_discount, v_tax, v_total,
    'USD', p_method, p_amount, now()
  )
  returning id into v_sale;

  -- Items + movimientos de stock (salida)
  for v_item in select * from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) loop
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);
    v_pname := nullif(v_item->>'name','');

    insert into sale_items (sale_id, store_id, product_id, employee_id, name, quantity, unit_price, discount_amount, tax_amount)
    values (v_sale, p_store_id, v_pid, v_emp.id, coalesce(v_pname,(select name from products where id = v_pid)), v_qty, v_price, v_disc, v_taxamount);

    -- movimiento de stock (out)
    insert into stock_movements (store_id, product_id, type, quantity, reason, ref_table, ref_id, created_by)
    values (p_store_id, v_pid, 'out', v_qty, 'sale', 'sales', v_sale, v_emp.id);
  end loop;

  return v_sale;
end;
$$;


ALTER FUNCTION "app"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."create_store"("p_business_id" "uuid", "p_name" "text", "p_default_tax" numeric DEFAULT 0.00, "p_currency_code" "text" DEFAULT 'USD'::"text", "p_country" "text" DEFAULT 'US'::"text", "p_city" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_store_id uuid;
begin
  if not app.is_owner(p_business_id) then
    raise exception 'Only owner can create stores';
  end if;

  insert into stores (business_id, name, default_tax, currency_code, country, city, is_active)
  values (p_business_id, p_name, coalesce(p_default_tax,0.00), coalesce(p_currency_code,'USD'), coalesce(p_country,'US'), p_city, true)
  returning id into v_store_id;

  -- Opcional: crear caja inicial para el nuevo store
  insert into cash_registers (store_id, name, is_active)
  values (v_store_id, 'Register 1', true);

  return v_store_id;
end;
$$;


ALTER FUNCTION "app"."create_store"("p_business_id" "uuid", "p_name" "text", "p_default_tax" numeric, "p_currency_code" "text", "p_country" "text", "p_city" "text") OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."employees" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "business_id" "uuid" NOT NULL,
    "auth_user_id" "uuid",
    "full_name" "text" NOT NULL,
    "email" "text",
    "role" "public"."employee_role" NOT NULL,
    "phone_number" "text",
    "second_phone_number" "text",
    "photo_url" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "last_login_at" timestamp with time zone,
    "requieres_pin_cash_register" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "pin_hash" "text",
    "internal_id" "text",
    "invitation_status" "public"."invitation_status" DEFAULT 'pending'::"public"."invitation_status",
    "is_fired" boolean DEFAULT false NOT NULL
);


ALTER TABLE "public"."employees" OWNER TO "postgres";


COMMENT ON COLUMN "public"."employees"."pin_hash" IS 'PIN de 6 dígitos hasheado para inicio de sesión rápido en el POS';



COMMENT ON COLUMN "public"."employees"."internal_id" IS 'ID numérico único generado por el frontend para el empleado';



CREATE OR REPLACE FUNCTION "app"."current_employee"() RETURNS "public"."employees"
    LANGUAGE "sql" STABLE
    AS $$
  select e.*
  from employees e
  where e.auth_user_id = auth.uid()
    and e.is_active = true
  limit 1;
$$;


ALTER FUNCTION "app"."current_employee"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."current_employee_in_store"("p_store_id" "uuid") RETURNS "public"."employees"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_emp employees;
  v_is_owner boolean := false;
  v_owner_email text;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Obtener la tienda
  select * into v_store
  from stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👤 Buscar si el usuario es empleado de la tienda
  select * into v_emp
  from employees e
  where e.auth_user_id = v_uid
    and e.store_id = p_store_id
  limit 1;

  -- ⚠️ Si está inactivo → error
  if found and not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 👑 Si no es empleado, verificar si es owner del negocio
  if not found then
    select exists(
      select 1
      from business b
      where b.id = v_store.business_id
        and b.auth_user_id = v_uid
    ) into v_is_owner;

    if v_is_owner then
      select email into v_owner_email from auth.users where id = v_uid;

      select 
        uuid_generate_v4() as id,
        p_store_id as store_id,
        v_store.business_id as business_id,
        v_uid as auth_user_id,
        'Owner (virtual)' as full_name,
        v_owner_email as email,
        'owner'::employee_role as role,
        null as phone_number,
        null as second_phone_number,
        null as photo_url,
        true as is_active,
        now() as created_at,
        now() as updated_at
      into v_emp;
    else
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;
  end if;

  return v_emp;
end;
$$;


ALTER FUNCTION "app"."current_employee_in_store"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."deactivate_employee"("p_employee_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_business uuid;
begin
  select business_id into v_business from employees where id = p_employee_id;
  if v_business is null then
    raise exception 'Employee not found';
  end if;
  if not app.is_owner(v_business) then
    raise exception 'Only owner can deactivate employees';
  end if;

  update employees
     set is_active = false
   where id = p_employee_id;
end;
$$;


ALTER FUNCTION "app"."deactivate_employee"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."get_authed_employee"("p_employee_id" "uuid") RETURNS "public"."employees"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app'
    AS $$
declare
  v_emp public.employees;
begin
  if auth.uid() is null then
    raise exception 'ERROR_AUTH_NOT_AUTHENTICATED';
  end if;

  -- Importante: esto evita que se evalúen policies de employees dentro de esta función
  set local row_security = off;

  select e.*
    into v_emp
  from public.employees e
  where e.id = p_employee_id
    and e.auth_user_id = auth.uid()
    and e.is_active = true
    and e.is_fired = false;

  if v_emp.id is null then
    raise exception 'ERROR_EMPLOYEE_ACCESS_DENIED';
  end if;

  return v_emp;
end;
$$;


ALTER FUNCTION "app"."get_authed_employee"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."get_or_create_stripe_customer"() RETURNS TABLE("business_id" "uuid", "user_id" "uuid", "user_email" "text", "provider_customer_id" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_owner boolean := false;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  set local row_security = off;

  -- 🧭 Verificar si el usuario es dueño de un negocio
  select exists(select 1 from business where auth_user_id = v_uid)
  into v_owner;

  if not v_owner then
    -- 🔍 Si no es dueño, buscar el negocio en el que trabaja
    return query
    with emp as (
      select
        e.business_id,
        u.id as user_id,
        u.email as user_email
      from employees e
      join auth.users u on u.id = v_uid
      where e.auth_user_id = v_uid
      limit 1
    ),
    sub as (
      select
        s.provider_customer_id,
        s.business_id
      from subscriptions s
      join emp on emp.business_id = s.business_id
      order by s.created_at desc
      limit 1
    )
    select
      emp.business_id,
      emp.user_id,
      emp.user_email,
      sub.provider_customer_id
    from emp
    left join sub on emp.business_id = sub.business_id;
  else
    -- 🧭 Si es dueño del negocio
    return query
    with biz as (
      select
        b.id as business_id,
        b.auth_user_id as user_id,
        u.email as user_email
      from business b
      join auth.users u on u.id = b.auth_user_id
      where b.auth_user_id = v_uid
      limit 1
    ),
    sub as (
      select
        s.provider_customer_id,
        s.business_id
      from subscriptions s
      join biz on biz.business_id = s.business_id
      order by s.created_at desc
      limit 1
    )
    select
      biz.business_id,
      biz.user_id,
      biz.user_email,
      sub.provider_customer_id
    from biz
    left join sub on biz.business_id = sub.business_id;
  end if;
end;
$$;


ALTER FUNCTION "app"."get_or_create_stripe_customer"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."get_or_create_stripe_customer"("p_business_id" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_customer_id text;
  v_email text;
  v_business_name text;
  v_subscription_id uuid;
begin
  -- 1️⃣ Buscar si ya hay un customer asociado en subscriptions
  select provider_customer_id, id
  into v_customer_id, v_subscription_id
  from subscriptions
  where business_id = p_business_id
  order by created_at desc
  limit 1;

  if v_customer_id is not null then
    return v_customer_id;
  end if;

  -- 2️⃣ Obtener información del negocio (para crear el cliente en Stripe)
  select b.name, u.email
  into v_business_name, v_email
  from business b
  join auth.users u on u.id = b.auth_user_id
  where b.id = p_business_id;

  -- 3️⃣ Llamar a la función Edge Function o REST API que crea el cliente en Stripe
  -- ⚠️ Aquí Supabase no puede hacer la llamada directamente a Stripe (sin extensión HTTP)
  -- Por eso deberás llamar a este RPC desde tu backend (Next.js),
  -- y tu backend creará el cliente con Stripe y luego hará el siguiente UPDATE ↓

  raise notice '❗Debe crear el cliente en Stripe desde el backend (Next.js) y luego actualizar subscriptions.provider_customer_id.';

  return null;
end;
$$;


ALTER FUNCTION "app"."get_or_create_stripe_customer"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."get_subscription_customer"() RETURNS TABLE("business_id" "uuid", "provider_customer_id" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  set local row_security = off;

  -- 🏢 1️⃣ Obtener el negocio asociado al usuario
  select b.id
  into v_business_id
  from business b
  where b.auth_user_id = v_uid
  limit 1;

  if not found then
    raise exception 'No business found for this user';
  end if;

  -- 💳 2️⃣ Obtener su suscripción más reciente
  return query
  select
    s.business_id,
    s.provider_customer_id
  from subscriptions s
  where s.business_id = v_business_id
  order by s.created_at desc
  limit 1;
end;
$$;


ALTER FUNCTION "app"."get_subscription_customer"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text" DEFAULT 'Employee'::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_business uuid;
  v_emp_id uuid;
begin
  -- Solo owner del business del store
  select business_id into v_business from stores where id = p_store_id;
  if v_business is null then
    raise exception 'Store not found';
  end if;
  if not app.is_owner(v_business) then
    raise exception 'Only owner can invite employees';
  end if;

  -- Crea fila "placeholder" sin auth_user_id aún (se completará cuando acepte)
  insert into employees (store_id, business_id, auth_user_id, full_name, email, role, is_active)
  values (p_store_id, v_business, null, p_full_name, p_email, p_role, true)
  returning id into v_emp_id;

  return v_emp_id;
end;
$$;


ALTER FUNCTION "app"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."is_admin_in_store"("p_store" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE
    AS $$
  select exists(
    select 1
    from employees e
    where e.store_id = p_store
      and e.auth_user_id = auth.uid()
      and e.role = 'admin'
      and e.is_active
  );
$$;


ALTER FUNCTION "app"."is_admin_in_store"("p_store" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."is_cashier_in_store"("p_store" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE
    AS $$
  select exists(
    select 1
    from employees e
    where e.store_id = p_store
      and e.auth_user_id = auth.uid()
      and e.role = 'cashier'
      and e.is_active
  );
$$;


ALTER FUNCTION "app"."is_cashier_in_store"("p_store" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."is_owner"("p_business" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE
    AS $$
  select exists(
    -- Caso 1: el usuario es el creador del negocio
    select 1 from business b
    where b.id = p_business
      and b.auth_user_id = auth.uid()
  )
  or exists(
    -- Caso 2: el usuario es empleado owner activo
    select 1 from employees e
    where e.business_id = p_business
      and e.auth_user_id = auth.uid()
      and e.role = 'owner'
      and e.is_active
  );
$$;


ALTER FUNCTION "app"."is_owner"("p_business" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."is_owner_in_store"("p_store" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE
    AS $$
  select exists(
    select 1
    from employees e
    where e.store_id = p_store
      and e.auth_user_id = auth.uid()
      and e.role = 'owner'
      and e.is_active
  );
$$;


ALTER FUNCTION "app"."is_owner_in_store"("p_store" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- No tener otro business
  select exists(select 1 from business b where b.auth_user_id = v_uid) into v_exists_business;
  if v_exists_business then
    raise exception 'User already owns a business';
  end if;

  -- No ser empleado activo de ningún business
  select exists(select 1 from employees e where e.auth_user_id = v_uid and e.is_active = true)
    into v_exists_employee;
  if v_exists_employee then
    raise exception 'User is already an employee of a business';
  end if;

  -- Crear business (USD y 0% por defecto se aplican en store)
  insert into business (auth_user_id, name)
  values (v_uid, coalesce(p_business_name,'My Business'))
  returning id into v_business_id;

  -- Store principal
  insert into stores (business_id, name, default_tax, currency_code, country, is_active)
  values (v_business_id, coalesce(p_store_name,'Main Store'), 0.00, 'USD', 'US', true)
  returning id into v_store_id;

  -- Owner employee
  insert into employees (store_id, business_id, auth_user_id, full_name, role, is_active)
  values (v_store_id, v_business_id, v_uid, 'Owner', 'owner', true)
  returning id into v_employee_id;

  -- Caja inicial
  insert into cash_registers (store_id, name, is_active)
  values (v_store_id, 'Main Register', true)
  returning id into v_register_id;

  return v_business_id;
end;
$$;


ALTER FUNCTION "app"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_store uuid;
  v_session uuid;
  v_emp employees;
begin
  select store_id into v_store from cash_registers where id = p_cash_register_id and is_active = true;
  if v_store is null then
    raise exception 'Cash register not found or inactive';
  end if;

  select * into v_emp from app.current_employee();
  if v_emp.id is null or v_emp.store_id <> v_store then
    raise exception 'You are not an employee of this store';
  end if;

  if not (v_emp.role = 'owner' or v_emp.role = 'admin' or v_emp.role = 'cashier') then
    raise exception 'Not allowed';
  end if;

  -- Si ya hay sesión abierta en esa caja, falla por constraint uq_open_session
  insert into cash_sessions (store_id, cash_register_id, opened_by_employee_id, opening_cash, status)
  values (v_store, p_cash_register_id, v_emp.id, coalesce(p_opening_cash,0), 'open')
  returning id into v_session;

  return v_session;
end;
$$;


ALTER FUNCTION "app"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_emp employees;
  v_id uuid;
begin
  select * into v_emp from app.current_employee();
  if v_emp.id is null or v_emp.store_id <> p_store then
    raise exception 'Not allowed: different store';
  end if;
  if not (v_emp.role = 'owner' or v_emp.role = 'admin') then
    raise exception 'Only owner/admin can remove stock';
  end if;

  insert into stock_movements (store_id, product_id, type, quantity, unit_cost, reason, created_by)
  values (p_store, p_product, 'out', p_qty, null, coalesce(p_reason,'manual_remove'), v_emp.id)
  returning id into v_id;
  return v_id;
end;
$$;


ALTER FUNCTION "app"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."touch_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  new.updated_at := now();
  return new;
end;
$$;


ALTER FUNCTION "app"."touch_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "app"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_business uuid;
begin
  select business_id into v_business from employees where id = p_employee_id;
  if v_business is null then
    raise exception 'Employee not found';
  end if;
  if not app.is_owner(v_business) then
    raise exception 'Only owner can update roles';
  end if;

  update employees set role = p_role where id = p_employee_id;
end;
$$;


ALTER FUNCTION "app"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."_resolve_billing_tier_by_price"("p_environment" "text", "p_price_id" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_env text := lower(coalesce(p_environment, 'live'));
  v_tier_id uuid;
begin
  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  if p_price_id is null or length(p_price_id) = 0 then
    raise exception 'ERROR_MISSING_PRICE_ID';
  end if;

  select t.id
    into v_tier_id
  from public.billing_tiers t
  where (t.stripe_config -> v_env ->> 'price_id') = p_price_id
    and t.is_active = true
  limit 1;

  if v_tier_id is null then
    raise exception 'ERROR_UNKNOWN_PRICE_ID';
  end if;

  return v_tier_id;
end;
$$;


ALTER FUNCTION "public"."_resolve_billing_tier_by_price"("p_environment" "text", "p_price_id" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."accept_invitation"("p_employee_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_target employees;
  v_new_business_id uuid;
  v_exists_business boolean;
begin
  if v_uid is null then raise exception 'AUTH_NOT_AUTHENTICATED'; end if;
  set local row_security = off;

  -- 1. Obtener email del usuario autenticado
  select email into v_email from auth.users where id = v_uid;

  -- 2. Buscar la invitación pendiente
  select * into v_target
  from employees
  where id = p_employee_id 
    and invitation_status = 'pending'
    and auth_user_id is null;

  if not found then raise exception 'INVITATION_NOT_FOUND_OR_ALREADY_ACCEPTED'; end if;

  -- 3. Validar email
  if lower(v_target.email) <> lower(v_email) then
    raise exception 'EMAIL_MISMATCH';
  end if;

  -- 4. 🚪 LA PUERTA ABIERTA: Crear su propio registro de Business si no tiene uno
  -- Verificamos si ya tiene un business propio (por si ya aceptó otra invitación antes)
  select exists(select 1 from business where auth_user_id = v_uid) into v_exists_business;
  
  if not v_exists_business then
    insert into business (auth_user_id, created_at)
    values (v_uid, now())
    returning id into v_new_business_id;
  end if;

  -- 5. Vincular y Activar el registro de empleado
  update employees
  set 
    auth_user_id = v_uid,
    invitation_status = 'accepted',
    updated_at = now()
  where id = p_employee_id;

  return json_build_object(
    'status', 'success',
    'message', 'INVITATION_ACCEPTED',
    'internal_id', v_target.internal_id,
    'store_id', v_target.store_id,
    'own_business_id', coalesce(v_new_business_id, (select id from business where auth_user_id = v_uid limit 1))
  );
end;
$$;


ALTER FUNCTION "public"."accept_invitation"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."accept_invitation"("p_store_id" "uuid", "p_role" "public"."employee_role", "p_full_name" "text" DEFAULT 'Empleado'::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_business business;
  v_email text;
  v_sub record;
  v_plan record;
  v_total_employees int;
  v_max_employees int;
  v_exists_same_store boolean;
  v_employee_id uuid;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Verificar la tienda
  select * into v_store from stores where id = p_store_id limit 1;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 🏢 Obtener el negocio asociado
  select * into v_business
  from business b
  where b.id = v_store.business_id
  limit 1;

  if v_business.id is null then
    raise exception 'BUSINESS_NOT_FOUND';
  end if;

  -- 📧 Obtener el correo del usuario autenticado
  select email into v_email from auth.users where id = v_uid;
  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  -- 🔎 Verificar si ya existe empleado con ese correo
  select exists(
    select 1 from employees
    where store_id = p_store_id
      and lower(email) = lower(v_email)
  ) into v_exists_same_store;

  if v_exists_same_store then
    raise exception 'EMPLOYEE_EXISTS';
  end if;

  -- 💳 Obtener la suscripción activa del negocio directamente
  select *
  into v_sub
  from subscriptions s
  where s.business_id = v_store.business_id
    and s.status in ('active', 'trialing', 'past_due', 'free')
  order by s.created_at desc
  limit 1;

  if not found then
    raise exception 'SUBSCRIPTION_NOT_FOUND';
  end if;

  -- 📦 Obtener el plan correspondiente
  select *
  into v_plan
  from plans p
  where p.id = v_sub.plan_id
  limit 1;

  if not found then
    raise exception 'PLAN_NOT_FOUND';
  end if;

  v_max_employees := coalesce(v_plan.max_employees, 0);

  if v_max_employees <= 0 then
    raise exception 'PLAN_INVALID_EMPLOYEE_LIMIT';
  end if;

  -- 📊 Contar empleados activos
  select count(*) into v_total_employees
from employees e
where e.store_id = p_store_id
  and e.is_active = true;


  if v_total_employees >= v_max_employees then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  -- ✅ Crear empleado
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    p_store_id,
    v_store.business_id,
    v_uid,
    coalesce(p_full_name, 'Empleado'),
    lower(v_email),
    p_role,
    true,
    now()
  )
  returning id into v_employee_id;

  return v_employee_id;
end;
$$;


ALTER FUNCTION "public"."accept_invitation"("p_store_id" "uuid", "p_role" "public"."employee_role", "p_full_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_fefo_stock_emergency"("p_store_id" "uuid", "p_product_id" "uuid", "p_qty" numeric, "p_expiration_date" "date", "p_cash_register_id" "uuid", "p_pin" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_product products;
  v_batch_id uuid;
  v_on_hand numeric := 0;
begin
  set local row_security = off;

  -- 👤 Empleado actual
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🔐 PIN (si aplica)
  if v_emp.requieres_pin_cash_register = true then
    if p_pin is null or not app.verify_employee_pin(v_emp.id, p_pin) then
      raise exception 'INVALID_PIN';
    end if;
  end if;

  -- 📦 Producto
  select * into v_product
  from products
  where id = p_product_id
    and store_id = p_store_id;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  -- 🚫 Debe ser FEFO
  if v_product.has_expiration is not true then
    raise exception 'PRODUCT_NOT_FEFO';
  end if;

  -- 🚫 Cantidad inválida
  if p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  -- 🚫 Fecha requerida
  if p_expiration_date is null then
    raise exception 'EXPIRATION_REQUIRED';
  end if;

 -- 📊 Stock FEFO vigente (NO vencido)
select coalesce(sum(quantity), 0)
into v_on_hand
from product_batches
where store_id = p_store_id
  and product_id = p_product_id
  and expiration_date >= current_date;

if v_on_hand > 0 then
  raise exception 'FEFO_EMERGENCY_ONLY_WHEN_OUT_OF_STOCK';
end if;


 insert into product_batches (
  store_id,
  product_id,
  expiration_date,
  quantity,
  created_by
)
values (
  p_store_id,
  p_product_id,
  p_expiration_date,
  p_qty,
  v_emp.id
)
on conflict (store_id, product_id, expiration_date)
do update set
  quantity = product_batches.quantity + excluded.quantity,
  updated_at = now()
returning id into v_batch_id;


  -- 🧾 Movimiento de entrada (EL TRIGGER actualiza stock_items)
  insert into stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    v_batch_id,
    'in',
    p_qty,
    'fefo_emergency',
    'cash_registers',
    p_cash_register_id,
    v_emp.id
  );

  return json_build_object(
    'batch_id', v_batch_id,
    'product_id', p_product_id,
    'quantity', p_qty,
    'expiration_date', p_expiration_date
  );
end;
$$;


ALTER FUNCTION "public"."add_fefo_stock_emergency"("p_store_id" "uuid", "p_product_id" "uuid", "p_qty" numeric, "p_expiration_date" "date", "p_cash_register_id" "uuid", "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_product_stock"("p_product_id" "uuid", "p_store_id" "uuid", "p_cash_register_id" "uuid", "p_units" integer DEFAULT 3, "p_pin" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_product products;
  v_register cash_registers;
  v_hash text;
  v_movement_id uuid;
  v_new_stock numeric;
begin
  set local row_security = off;

  -- 🏪 Validar tienda
  select * into v_store from stores where id = p_store_id;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;
  if not v_store.is_active then
    raise exception 'STORE_DEACTIVATED';
  end if;

  -- 👤 Obtener empleado actual y validar acceso
  v_self := app.current_employee_in_store(p_store_id);
  if v_self.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;
  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🧾 Validar producto
  select * into v_product from products where id = p_product_id and store_id = p_store_id;
  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  -- 💰 Validar caja registradora
  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  -- 🔐 Validar PIN si el empleado lo requiere
  if v_self.requieres_pin_cash_register then
    if p_pin is null or length(trim(p_pin)) < 4 then
      raise exception 'PIN_REQUIRED';
    end if;

    select pin_hash into v_hash from cash_registers where id = p_cash_register_id;
    if v_hash is null then
      raise exception 'CASH_REGISTER_NO_PIN';
    end if;
    if crypt(p_pin, v_hash) <> v_hash then
      raise exception 'PIN_INVALID';
    end if;
  end if;

  -- 📦 Registrar el movimiento de stock (usando la función oficial)
  v_movement_id := add_stock(p_store_id, p_product_id, p_units, null);

  -- 📊 Obtener stock actualizado
  v_new_stock := get_stock(p_store_id, p_product_id);

  -- ✅ Retornar JSON estructurado
  return json_build_object(
    'success', true,
    'message', format('Stock increased by %s units for product %s', p_units, v_product.name),
    'movement_id', v_movement_id,
    'product', json_build_object(
      'id', v_product.id,
      'name', v_product.name,
      'new_stock', v_new_stock
    ),
    'employee', json_build_object(
      'id', v_self.id,
      'full_name', v_self.full_name,
      'role', v_self.role
    ),
    'store', json_build_object(
      'id', v_store.id,
      'name', v_store.name
    )
  );
end;
$$;


ALTER FUNCTION "public"."add_product_stock"("p_product_id" "uuid", "p_store_id" "uuid", "p_cash_register_id" "uuid", "p_units" integer, "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric DEFAULT NULL::numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_id uuid;
begin
  -- 👤 Obtener empleado actual dentro de la tienda
  v_emp := app.current_employee_in_store(p_store);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  -- 📥 Registrar movimiento de entrada
  insert into stock_movements (
    store_id,
    product_id,
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store,
    p_product,
    'in',
    p_qty,
    p_cost,
    'manual_add',
    v_emp.id
  )
  returning id into v_id;

  return v_id;
end;
$$;


ALTER FUNCTION "public"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."add_stock_with_expiration"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_expiration_date" timestamp with time zone, "p_cost" numeric DEFAULT NULL::numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_batch_id uuid;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  -- 📦 Crear o acumular batch
  insert into product_batches (
    store_id,
    product_id,
    expiration_date,
    quantity,
    created_by
  )
  values (
    p_store,
    p_product,
    p_expiration_date,
    p_qty,
    v_emp.id
  )
  on conflict (store_id, product_id, expiration_date)
  do update set
    quantity = product_batches.quantity + excluded.quantity,
    updated_at = now()
  returning id into v_batch_id;

  -- 🧾 Registrar movimiento (EL TRIGGER HACE EL RESTO)
  insert into stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    unit_cost,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store,
    p_product,
    v_batch_id,
    'in',
    p_qty,
    p_cost,
    'manual_add_exp',
    'product_batches',
    v_batch_id,
    v_emp.id
  );

  return v_batch_id;
end;
$$;


ALTER FUNCTION "public"."add_stock_with_expiration"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_expiration_date" timestamp with time zone, "p_cost" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cancel_sale"("p_sale_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_sale sales;
begin
  select * into v_sale
  from sales
  where id = p_sale_id;

  if v_sale.id is null then
    raise exception 'SALE_NOT_FOUND';
  end if;

  if not (app.is_owner(v_sale.business_id) or app.is_admin_in_store(v_sale.store_id)) then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  if v_sale.status = 'canceled' then
    return;
  end if;

  update sales
  set status = 'canceled'
  where id = p_sale_id;

  insert into stock_movements (
    store_id,
    product_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  select
    si.store_id,
    si.product_id,
    'adjust',
    si.quantity,
    'sale_cancel',
    'sales',
    p_sale_id,
    v_sale.employee_id
  from sale_items si
  where si.sale_id = p_sale_id;
end;
$$;


ALTER FUNCTION "public"."cancel_sale"("p_sale_id" "uuid") OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."cash_registers" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "pin_hash" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."cash_registers" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."change_cash_register_pin"("p_cash_register_id" "uuid", "p_new_pin" "text") RETURNS "public"."cash_registers"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_self employees;
  v_register cash_registers;
  v_store stores;
begin
  set local row_security = off;

  -- Buscar la caja
  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  -- Verificar que la tienda esté activa
  select * into v_store from stores where id = v_register.store_id;
  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- Verificar que la caja esté activa
  if not v_register.is_active then
    raise exception 'CASH_REGISTER_INACTIVE';
  end if;

  -- Validar permisos del usuario actual
  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED';
  end if;
  if v_self.role = 'admin' and not v_self.is_active then
    raise exception 'ADMIN_INACTIVE';
  end if;

  -- 🔐 Actualizar el hash del PIN correctamente
  update cash_registers
  set pin_hash = crypt(p_new_pin, gen_salt('bf')),
      updated_at = now()
  where id = p_cash_register_id
  returning * into v_register;

  return v_register;
end;
$$;


ALTER FUNCTION "public"."change_cash_register_pin"("p_cash_register_id" "uuid", "p_new_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."check_employee_exists_with_role"("p_store_id" "uuid", "p_email" "text") RETURNS TABLE("already_exists" boolean, "existing_role" "public"."employee_role", "current_user_role" "public"."employee_role")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_business business;
  v_emp employees;
  v_plan json;
  v_total_employees int;
  v_max_employees int;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Obtener la tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👑 Verificar si el usuario actual es dueño del negocio de la tienda
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  if v_business.id is null then
    -- 👤 Si no es dueño, verificar si es empleado activo del store
    select * into v_emp
    from employees e
    where e.auth_user_id = v_uid
      and e.store_id = p_store_id
      and e.is_active = true
    limit 1;

    if not found then
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;
  end if;

  -- 💳 Obtener el plan actual del negocio propietario
  v_plan := get_current_plan(p_store_id);
  v_max_employees := (v_plan->>'max_employees')::int;

  if v_max_employees is null or v_max_employees <= 0 then
    raise exception 'PLAN_INVALID_EMPLOYEE_LIMIT';
  end if;

  -- 📊 Contar empleados activos del negocio
  select count(*) into v_total_employees
from employees e
where e.store_id = p_store_id
  and e.is_active = true;

  -- 🚫 Validar límite
  if v_total_employees >= v_max_employees then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  -- ✅ Retornar información de existencia y roles
  return query
  select
    exists(
      select 1
      from employees e
      where e.store_id = p_store_id
        and lower(e.email) = lower(p_email)
        and e.is_active = true
    ) as already_exists,

    (
      select e.role
      from employees e
      where e.store_id = p_store_id
        and lower(e.email) = lower(p_email)
        and e.is_active = true
      limit 1
    ) as existing_role,

    (
      select e.role
      from employees e
      where e.auth_user_id = v_uid
        and e.business_id = v_store.business_id
        and e.is_active = true
      limit 1
    ) as current_user_role;
end;
$$;


ALTER FUNCTION "public"."check_employee_exists_with_role"("p_store_id" "uuid", "p_email" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."check_user_business_status"() RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_employee_id uuid;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- Buscar si tiene un negocio propio
  select id into v_business_id
  from business
  where auth_user_id = v_uid
  limit 1;

  -- Buscar si es empleado activo
  select id into v_employee_id
  from employees
  where auth_user_id = v_uid
    and is_active = true
  limit 1;

  return json_build_object(
    'has_business', v_business_id is not null,
    'has_employee', v_employee_id is not null,
    'business_id', v_business_id,
    'employee_id', v_employee_id
  );
end;
$$;


ALTER FUNCTION "public"."check_user_business_status"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."close_cash_register"("p_cash_register_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_self employees;
  v_register cash_registers;
  v_store stores;
begin
  set local row_security = off;

  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then raise exception 'CASH_REGISTER_NOT_FOUND'; end if;

  select * into v_store from stores where id = v_register.store_id;
  if not v_store.is_active then raise exception 'STORE_INACTIVE'; end if;

  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED';
  end if;

  if (v_self.role in ('admin', 'cashier')) and not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  update cash_sessions
  set closed_at = now(),
      closed_by = v_self.id
  where cash_register_id = p_cash_register_id
    and closed_at is null;
end;
$$;


ALTER FUNCTION "public"."close_cash_register"("p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric, "p_pin" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_store uuid;
  v_emp employees;
  v_session cash_sessions;
  v_register cash_registers;
begin
  set local row_security = off;

  -- 🧾 1️⃣ Buscar la sesión abierta por ID
  select * into v_session
  from public.cash_sessions
  where id = p_session_id
    and status = 'open'; -- 🔍 Asegurarse de que esté abierta

  if not found then
    raise exception 'SESSION_NOT_FOUND';
  end if;

  -- 🏦 2️⃣ Obtener la caja asociada
  select * into v_register
  from public.cash_registers
  where id = v_session.cash_register_id;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_store := v_register.store_id;

  -- 👤 3️⃣ Verificar empleado actual en la tienda
  select * into v_emp
  from app.current_employee_in_store(v_store);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  -- 🔐 4️⃣ Validar PIN si aplica
  if v_emp.requieres_pin_cash_register and v_register.pin_hash is not null then
    if p_pin is null then
      raise exception 'PIN_REQUIRED';
    end if;

    if crypt(p_pin, v_register.pin_hash) <> v_register.pin_hash then
      raise exception 'PIN_INVALID';
    end if;
  end if;

  -- 🔒 5️⃣ Cerrar la sesión (solo si sigue abierta)
  update public.cash_sessions
  set
    status = 'closed',
    closed_at = now(),
    closed_by_employee_id = v_emp.id,
    closing_cash = coalesce(p_closing_cash, 0)
  where id = p_session_id
    and status = 'open'; -- 💡 evita doble cierre

  if not found then
    raise exception 'SESSION_ALREADY_CLOSED';
  end if;

end;
$$;


ALTER FUNCTION "public"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric, "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."consume_stock_fefo"("p_store_id" "uuid", "p_product_id" "uuid", "p_quantity" numeric, "p_ref_sale_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_remaining numeric := p_quantity;
  v_batch record;
begin
  set local row_security = off;

  -- 👤 Validar empleado en tienda
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🔁 FEFO: consumir batches por fecha más próxima
  for v_batch in
    select *
    from product_batches
    where store_id = p_store_id
      and product_id = p_product_id
      and quantity > 0
      and expiration_date >= current_date
    order by expiration_date asc
    for update
  loop
    exit when v_remaining <= 0;

    if v_batch.quantity >= v_remaining then
      -- 🧮 Consumo parcial
      update product_batches
      set quantity = quantity - v_remaining,
          updated_at = now()
      where id = v_batch.id;

      insert into stock_movements (
        store_id,
        product_id,
        batch_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      ) values (
        p_store_id,
        p_product_id,
        v_batch.id,
        'out',
        v_remaining,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        v_emp.id
      );

      v_remaining := 0;

    else
      -- 🧮 Consumir batch completo
      update product_batches
      set quantity = 0,
          updated_at = now()
      where id = v_batch.id;

      insert into stock_movements (
        store_id,
        product_id,
        batch_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      ) values (
        p_store_id,
        p_product_id,
        v_batch.id,
        'out',
        v_batch.quantity,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        v_emp.id
      );

      v_remaining := v_remaining - v_batch.quantity;
    end if;
  end loop;

 if v_remaining > 0 then

  insert into stock_movements (
    store_id,
    product_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  ) values (
    p_store_id,
    p_product_id,
    'out',
    v_remaining,
    'emergency_sale_fefo',
    'sales',
    p_ref_sale_id,
    v_emp.id
  );

end if;
end;
$$;


ALTER FUNCTION "public"."consume_stock_fefo"("p_store_id" "uuid", "p_product_id" "uuid", "p_quantity" numeric, "p_ref_sale_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_business"("p_store_name" "text" DEFAULT 'Sucursal Principal'::"text", "p_register_name" "text" DEFAULT 'Caja Principal'::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_free_plan_id uuid;
  v_subscription_id uuid;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  set local row_security = off;

  select email into v_email from auth.users where id = v_uid;
  if v_email is null then
    raise exception 'Email not found for authenticated user';
  end if;

  -- 🚫 Evitar que un usuario tenga más de un negocio
  select exists(select 1 from business where auth_user_id = v_uid)
  into v_exists_business;
  if v_exists_business then
    raise exception 'User already owns a business';
  end if;

  -- 🚫 Evitar que el usuario ya sea empleado en otro negocio
  select exists(select 1 from employees where auth_user_id = v_uid and is_active = true)
  into v_exists_employee;
  if v_exists_employee then
    raise exception 'User is already an employee of another business';
  end if;

  -- 🏢 Crear negocio
  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  -- 🏬 Crear store principal
  insert into stores (business_id, name, default_tax, currency_code, country, is_active, created_at)
  values (
    v_business_id,
    coalesce(p_store_name, 'Sucursal Principal'),
    0.00,
    'USD',
    'US',
    true,
    now()
  )
  returning id into v_store_id;

  -- 👤 Crear empleado owner
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    'Owner',
    v_email,
    'owner',
    true,
    now()
  )
  returning id into v_employee_id;

  -- 💵 Crear caja principal
  insert into cash_registers (store_id, name, is_active, created_at)
  values (
    v_store_id,
    coalesce(p_register_name, 'Caja Principal'),
    true,
    now()
  )
  returning id into v_register_id;

  -- 💳 Buscar plan FREE
  select id
  into v_free_plan_id
  from plans
  where lower(name) = 'free'
  limit 1;

  if v_free_plan_id is null then
    raise exception 'Free plan not found in plans table';
  end if;

  -- 🧾 Crear suscripción FREE inicial
  insert into subscriptions (
    business_id,
    provider,
    status,
    plan_id,
    current_period_start,
    current_period_end,
    created_at
  )
  values (
    v_business_id,
    'internal',
    'free',
    v_free_plan_id,
    now(),
    now() + interval '100 years', -- Free no expira
    now()
  )
  returning id into v_subscription_id;

  -- 📦 Retornar resumen completo
  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'register_id', v_register_id,
    'subscription_id', v_subscription_id,
    'plan', 'Free'
  );
end;
$$;


ALTER FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_business"("p_store_name" "text" DEFAULT 'Sucursal Principal'::"text", "p_register_name" "text" DEFAULT 'Caja Principal'::"text", "p_employee_name" "text" DEFAULT 'Owner'::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_free_plan_id uuid;
  v_subscription_id uuid;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  select email into v_email from auth.users where id = v_uid;
  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  -- 🚫 Evitar que un usuario tenga más de un negocio
  select exists(select 1 from business where auth_user_id = v_uid)
  into v_exists_business;
  if v_exists_business then
    raise exception 'BUSINESS_ALREADY_EXISTS';
  end if;

  -- 🚫 Evitar que el usuario ya sea empleado en otro negocio
  select exists(select 1 from employees where auth_user_id = v_uid and is_active = true)
  into v_exists_employee;
  if v_exists_employee then
    raise exception 'EMPLOYEE_ALREADY_EXISTS';
  end if;

  -- 🏢 Crear negocio
  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  -- 🏬 Crear store principal
  insert into stores (business_id, name, default_tax, currency_code, country, is_active, created_at)
  values (
    v_business_id,
    coalesce(p_store_name, 'Sucursal Principal'),
    0.00,
    'USD',
    'US',
    true,
    now()
  )
  returning id into v_store_id;

  -- 👤 Crear empleado owner
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    coalesce(p_employee_name, 'Owner'),
    v_email,
    'owner',
    true,
    now()
  )
  returning id into v_employee_id;

  -- 💵 Crear caja principal
  insert into cash_registers (store_id, name, is_active, created_at)
  values (
    v_store_id,
    coalesce(p_register_name, 'Caja Principal'),
    true,
    now()
  )
  returning id into v_register_id;

  -- 💳 Buscar plan FREE
  select id
  into v_free_plan_id
  from plans
  where name = 'free'
  limit 1;

  if v_free_plan_id is null then
    raise exception 'PLAN_FREE_NOT_FOUND';
  end if;

  -- 🧾 Crear suscripción FREE inicial
  insert into subscriptions (
    business_id,
    provider,
    status,
    plan_id,
    current_period_start,
    current_period_end,
    created_at
  )
  values (
    v_business_id,
    'internal',
    'free',
    v_free_plan_id,
    now(),
    now() + interval '100 years', -- Free no expira
    now()
  )
  returning id into v_subscription_id;

  -- 📦 Retornar resumen completo
  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'register_id', v_register_id,
    'subscription_id', v_subscription_id,
    'plan', 'Free'
  );
end;
$$;


ALTER FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_business"("p_store_name" "text" DEFAULT 'Sucursal Principal'::"text", "p_register_name" "text" DEFAULT 'Caja Principal'::"text", "p_employee_name" "text" DEFAULT 'Owner'::"text", "p_country" "text" DEFAULT 'US'::"text", "p_currency_code" "text" DEFAULT 'USD'::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_free_plan_id uuid;
  v_subscription_id uuid;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  select email into v_email
  from auth.users
  where id = v_uid;

  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  -- 🚫 Un solo negocio por usuario
  select exists(
    select 1 from business where auth_user_id = v_uid
  )
  into v_exists_business;

  if v_exists_business then
    raise exception 'BUSINESS_ALREADY_EXISTS';
  end if;

  -- 🚫 No permitir que ya sea empleado activo
  select exists(
    select 1
    from employees
    where auth_user_id = v_uid
      and is_active = true
  )
  into v_exists_employee;

  if v_exists_employee then
    raise exception 'EMPLOYEE_ALREADY_EXISTS';
  end if;

  -- 🏢 Crear negocio
  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  -- 🏬 Crear store principal (country y currency como parámetros)
  insert into stores (
    business_id,
    name,
    currency_code,
    country,
    is_active,
    created_at
  )
  values (
    v_business_id,
    coalesce(p_store_name, 'Sucursal Principal'),
    coalesce(p_currency_code, 'USD'),
    coalesce(p_country, 'US'),
    true,
    now()
  )
  returning id into v_store_id;

  -- 👤 Crear empleado owner
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    coalesce(p_employee_name, 'Owner'),
    v_email,
    'owner',
    true,
    now()
  )
  returning id into v_employee_id;

  -- 💵 Crear caja principal
  insert into cash_registers (
    store_id,
    name,
    is_active,
    created_at
  )
  values (
    v_store_id,
    coalesce(p_register_name, 'Caja Principal'),
    true,
    now()
  )
  returning id into v_register_id;

  -- 💳 Obtener plan FREE
  select id
  into v_free_plan_id
  from plans
  where name = 'free'
  limit 1;

  if v_free_plan_id is null then
    raise exception 'PLAN_FREE_NOT_FOUND';
  end if;

  -- 🧾 Crear suscripción FREE
  insert into subscriptions (
    business_id,
    provider,
    status,
    plan_id,
    current_period_start,
    current_period_end,
    created_at
  )
  values (
    v_business_id,
    'internal',
    'free',
    v_free_plan_id,
    now(),
    now() + interval '100 years',
    now()
  )
  returning id into v_subscription_id;

  -- 📦 Respuesta
  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'register_id', v_register_id,
    'subscription_id', v_subscription_id,
    'plan', 'Free',
    'country', coalesce(p_country, 'US'),
    'currency', coalesce(p_currency_code, 'USD')
  );
end;
$$;


ALTER FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_business"("p_store_name" "text" DEFAULT 'Sucursal Principal'::"text", "p_register_name" "text" DEFAULT 'Caja Principal'::"text", "p_employee_name" "text" DEFAULT 'Owner'::"text", "p_country" "text" DEFAULT 'US'::"text", "p_currency_code" "text" DEFAULT 'USD'::"text", "p_pin_hash" "text" DEFAULT NULL::"text", "p_city" "text" DEFAULT 'No definida'::"text", "p_store_type" "text" DEFAULT 'other'::"text", "p_employee_count" "text" DEFAULT '1-2'::"text", "p_uses_pos_system" boolean DEFAULT false, "p_previous_pos_name" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_free_plan_id uuid;
  v_subscription_id uuid;
  v_generated_internal_id text; 
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

 -- 1. Generar internal_id único de 10 dígitos para el Owner
  loop
    -- Genera un número entre 1,000,000,000 y 9,999,999,999
    v_generated_internal_id := (floor(random() * 9000000000) + 1000000000)::text;
    
    exit when not exists (select 1 from employees where internal_id = v_generated_internal_id);
  end loop;

  select email into v_email
  from auth.users
  where id = v_uid;

  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  -- 🚫 Un solo negocio por usuario
  select exists(select 1 from business where auth_user_id = v_uid) into v_exists_business;
  if v_exists_business then
    raise exception 'BUSINESS_ALREADY_EXISTS';
  end if;

  -- 🚫 No permitir que ya sea empleado activo
  select exists(select 1 from employees where auth_user_id = v_uid and is_active = true) into v_exists_employee;
  if v_exists_employee then
    raise exception 'EMPLOYEE_ALREADY_EXISTS';
  end if;

  -- 🏢 Crear negocio
  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  -- 🏬 Crear store principal (ACTUALIZADO CON LOS NUEVOS CAMPOS)
  insert into stores (
    business_id, 
    name, 
    currency_code, 
    country, 
    city, 
    store_type, 
    employee_count, 
    uses_pos_system, 
    previous_pos_name, 
    is_active, 
    created_at
  )
  values (
    v_business_id, 
    coalesce(p_store_name, 'Sucursal Principal'), 
    coalesce(p_currency_code, 'USD'), 
    coalesce(p_country, 'US'),
    p_city,
    p_store_type,
    p_employee_count,
    p_uses_pos_system,
    p_previous_pos_name,
    true, 
    now()
  )
  returning id into v_store_id;

  -- 👤 Crear empleado owner
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    internal_id,
    full_name,
    email,
    role,
    pin_hash,
    invitation_status,
    is_active,
    is_fired,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    v_generated_internal_id,
    coalesce(p_employee_name, 'Owner'),
    v_email,
    'owner',
    p_pin_hash,
    'accepted',
    true,
    false,
    now()
  )
  returning id into v_employee_id;

  -- 💵 Crear caja principal
  insert into cash_registers (store_id, name, is_active, created_at)
  values (v_store_id, coalesce(p_register_name, 'Caja Principal'), true, now())
  returning id into v_register_id;

  -- 💳 Obtener plan FREE y crear suscripción
  select id into v_free_plan_id from plans where name = 'free' limit 1;
  if v_free_plan_id is null then
    raise exception 'PLAN_FREE_NOT_FOUND';
  end if;

  insert into subscriptions (business_id, provider, status, plan_id, current_period_start, current_period_end, created_at)
  values (v_business_id, 'internal', 'free', v_free_plan_id, now(), now() + interval '100 years', now())
  returning id into v_subscription_id;

  -- 📦 Respuesta
  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'internal_id', v_generated_internal_id,
    'register_id', v_register_id,
    'subscription_id', v_subscription_id,
    'plan', 'Free',
    'country', coalesce(p_country, 'US'),
    'currency', coalesce(p_currency_code, 'USD')
  );
end;
$$;


ALTER FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_business_account"("p_store_name" "text" DEFAULT 'Sucursal Principal'::"text", "p_register_name" "text" DEFAULT 'Caja Principal'::"text", "p_employee_name" "text" DEFAULT 'Owner'::"text", "p_country" "text" DEFAULT 'US'::"text", "p_currency_code" "text" DEFAULT 'USD'::"text", "p_pin_hash" "text" DEFAULT NULL::"text", "p_city" "text" DEFAULT 'No definida'::"text", "p_store_type" "text" DEFAULT 'other'::"text", "p_employee_count" "text" DEFAULT '1-2'::"text", "p_uses_pos_system" boolean DEFAULT false, "p_previous_pos_name" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_generated_internal_id text; 
begin
  if v_uid is null then
    raise exception 'ERROR_AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- Generar internal_id único
  loop
    v_generated_internal_id := (floor(random() * 9000000000) + 1000000000)::text;
    exit when not exists (
      select 1 from employees where internal_id = v_generated_internal_id
    );
  end loop;

  select email into v_email
  from auth.users
  where id = v_uid;

  if v_email is null then
    raise exception 'ERROR_AUTH_EMAIL_NOT_FOUND';
  end if;

  -- Solo un negocio por owner
  select exists(select 1 from business where auth_user_id = v_uid)
  into v_exists_business;

  if v_exists_business then
    raise exception 'ERROR_BUSINESS_ALREADY_EXISTS';
  end if;

  -- Evitar duplicado como empleado
  select exists(
    select 1 from employees
    where auth_user_id = v_uid and is_active = true
  )
  into v_exists_employee;

  if v_exists_employee then
    raise exception 'ERROR_EMPLOYEE_ALREADY_EXISTS';
  end if;

  -- Crear negocio
  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  -- Crear store
  insert into stores (
    business_id, name, currency_code, country,
    city, store_type, employee_count,
    uses_pos_system, previous_pos_name,
    is_active, created_at
  )
  values (
    v_business_id,
    coalesce(p_store_name, 'Sucursal Principal'),
    coalesce(p_currency_code, 'USD'),
    coalesce(p_country, 'US'),
    p_city,
    p_store_type,
    p_employee_count,
    p_uses_pos_system,
    p_previous_pos_name,
    true,
    now()
  )
  returning id into v_store_id;

  -- Crear owner
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    internal_id,
    full_name,
    email,
    role,
    pin_hash,
    invitation_status,
    is_active,
    is_fired,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    v_generated_internal_id,
    coalesce(p_employee_name, 'Owner'),
    v_email,
    'owner',
    p_pin_hash,
    'accepted',
    true,
    false,
    now()
  )
  returning id into v_employee_id;

  -- Crear caja principal
  insert into cash_registers (store_id, name, is_active, created_at)
  values (v_store_id, coalesce(p_register_name, 'Caja Principal'), true, now())
  returning id into v_register_id;

  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'internal_id', v_generated_internal_id,
    'register_id', v_register_id,
    'country', coalesce(p_country, 'US'),
    'currency', coalesce(p_currency_code, 'USD')
  );
end;
$$;


ALTER FUNCTION "public"."create_business_account"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_cash_register"("p_store_id" "uuid", "p_name" "text", "p_pin" "text") RETURNS "public"."cash_registers"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_self employees;
  v_store stores;
  v_business business;
  v_new cash_registers;
  v_plan json;
  v_total_registers int;
  v_max_registers int;
begin
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Obtener la tienda
  select * into v_store from stores where id = p_store_id limit 1;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 🧑 Verificar permisos
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  if v_business.id is null then
    select * into v_self
    from employees e
    where e.auth_user_id = v_uid
      and e.store_id = p_store_id
      and e.is_active = true
    limit 1;

    if not found then
      raise exception 'ACCESS_DENIED';
    end if;

    if v_self.role not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED';
    end if;
  end if;

  -- 💳 Obtener el plan actual
  v_plan := get_current_plan(p_store_id);
  v_max_registers := (v_plan->>'max_cash_registers')::int;

  if v_max_registers is null or v_max_registers <= 0 then
    raise exception 'PLAN_INVALID';
  end if;

  -- 📊 Contar cajas registradoras activas SOLO en esta tienda
  select count(*) into v_total_registers
  from cash_registers cr
  where cr.store_id = p_store_id;

  -- 🚫 Validar límite por tienda
  if v_total_registers >= v_max_registers then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  -- ✅ Crear nueva caja registradora
  insert into cash_registers (store_id, name, pin_hash, is_active)
  values (
    p_store_id,
    p_name,
    crypt(p_pin, gen_salt('bf')),
    true
  )
  returning * into v_new;

  return v_new;
end;
$$;


ALTER FUNCTION "public"."create_cash_register"("p_store_id" "uuid", "p_name" "text", "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_invitation_employee"("p_store_id" "uuid", "p_email" "text", "p_full_name" "text", "p_role" "public"."employee_role", "p_internal_id" "text", "p_pin_hash" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_business_id uuid;
  v_emp_id uuid;
  v_plan json;
  v_total_employees int;
  v_max_employees int;
begin
  -- 1. Seguridad básica
  if v_uid is null then raise exception 'AUTH_NOT_AUTHENTICATED'; end if;
  set local row_security = off;

  -- 2. Validar Tienda y Negocio
  select s.business_id into v_business_id 
  from stores s join business b on s.business_id = b.id
  where s.id = p_store_id and b.auth_user_id = v_uid;

  if not found then raise exception 'ACCESS_NOT_OWNER_OR_STORE_NOT_FOUND'; end if;

  -- 3. Validar Límites del Plan (Usando tu lógica existente)
  v_plan := get_current_plan(p_store_id);
  v_max_employees := (v_plan->>'max_employees')::int;

  select count(*) into v_total_employees from employees 
  where store_id = p_store_id and is_active = true;

  if v_total_employees >= v_max_employees then 
    raise exception 'PLAN_LIMIT_REACHED'; 
  end if;

  -- 4. Validar Duplicados (Email o Internal ID en la misma tienda)
  if exists (
    select 1 from employees 
    where store_id = p_store_id 
    and (lower(email) = lower(p_email) or internal_id = p_internal_id)
  ) then 
    raise exception 'EMPLOYEE_ALREADY_EXISTS_OR_ID_TAKEN'; 
  end if;

  -- 5. Insertar con estado PENDIENTE y auth_user_id en NULL
  insert into employees (
    store_id,
    business_id,
    full_name,
    email,
    role,
    internal_id,
    pin_hash,
    invitation_status,
    is_active,
    auth_user_id
  )
  values (
    p_store_id,
    v_business_id,
    p_full_name,
    lower(p_email),
    p_role,
    p_internal_id,
    p_pin_hash,
    'pending',
    true, -- Está activo para el POS pero pendiente de Auth
    null
  )
  returning id into v_emp_id;

  return v_emp_id;
end;
$$;


ALTER FUNCTION "public"."create_invitation_employee"("p_store_id" "uuid", "p_email" "text", "p_full_name" "text", "p_role" "public"."employee_role", "p_internal_id" "text", "p_pin_hash" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text" DEFAULT NULL::"text", "p_price" numeric DEFAULT 0, "p_cost_price" numeric DEFAULT NULL::numeric, "p_tax" numeric DEFAULT 0, "p_category_id" "uuid" DEFAULT NULL::"uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_self employees;
  v_store stores;
  v_business business;
  v_plan json;
  v_pid uuid;
  v_total_products int;
  v_max_products int;
begin
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Obtener la tienda
  select * into v_store from stores where id = p_store_id limit 1;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 🧑 Buscar si el usuario es dueño del negocio de la tienda
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  if v_business.id is null then
    -- 👤 No es dueño, buscar como empleado activo
    select * into v_self
    from employees e
    where e.auth_user_id = v_uid
      and e.store_id = p_store_id
      and e.is_active = true
    limit 1;

    if not found then
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;

    if v_self.role not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
    end if;
  end if;

  -- 💳 Obtener plan del negocio propietario de la tienda
  v_plan := get_current_plan(p_store_id);
  v_max_products := (v_plan->>'max_products')::int;

  if v_max_products is null or v_max_products <= 0 then
    raise exception 'PLAN_INVALID';
  end if;

  -- 📊 Contar productos del negocio
  -- 📊 Contar productos creados en la tienda actual (no por negocio)
select count(*) into v_total_products
from products p
where p.store_id = p_store_id;


  -- 🚫 Validar límite
  if v_total_products >= v_max_products then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  -- ✅ Crear producto
  insert into products (
    store_id,
    category_id,
    name,
    sku,
    price,
    cost_price,
    tax,
    status
  )
  values (
    p_store_id,
    p_category_id,
    p_name,
    p_sku,
    coalesce(p_price, 0),
    p_cost_price,
    coalesce(p_tax, 0),
    'active'
  )
  returning id into v_pid;

  return v_pid;
end;
$$;


ALTER FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid") OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."products" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "category_id" "uuid",
    "name" "text" NOT NULL,
    "sku" "text",
    "price" numeric(12,2) DEFAULT 0 NOT NULL,
    "cost_price" numeric(12,2),
    "tax" numeric(8,2) DEFAULT 0.00 NOT NULL,
    "status" "public"."product_status" DEFAULT 'active'::"public"."product_status" NOT NULL,
    "barcode" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "has_expiration" boolean DEFAULT false NOT NULL,
    "secondary_price" numeric(12,2),
    "tertiary_price" numeric(12,2),
    "image_url" "text",
    CONSTRAINT "chk_secondary_price_positive" CHECK ((("secondary_price" IS NULL) OR ("secondary_price" >= (0)::numeric))),
    CONSTRAINT "chk_tertiary_price_positive" CHECK ((("tertiary_price" IS NULL) OR ("tertiary_price" >= (0)::numeric)))
);


ALTER TABLE "public"."products" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text" DEFAULT NULL::"text", "p_price" numeric DEFAULT 0, "p_secondary_price" numeric DEFAULT NULL::numeric, "p_tertiary_price" numeric DEFAULT NULL::numeric, "p_cost_price" numeric DEFAULT NULL::numeric, "p_tax" numeric DEFAULT 0, "p_category_id" "uuid" DEFAULT NULL::"uuid", "p_barcode" "text" DEFAULT NULL::"text", "p_has_expiration" boolean DEFAULT false) RETURNS SETOF "public"."products"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_is_allowed boolean := false;
  v_plan json;
  v_max_products int;
  v_total_products int;
begin
  if v_uid is null then raise exception 'NOT_AUTHENTICATED'; end if;

  -- 1. Validar acceso (Dueño o Empleado Admin)
  select business_id into v_business_id from stores where id = p_store_id;
  
  -- Verificar si es el dueño
  select exists(select 1 from business where id = v_business_id and auth_user_id = v_uid) into v_is_allowed;
  
  -- Si no es dueño, verificar si es empleado admin/owner
  if not v_is_allowed then
    select exists(
      select 1 from employees 
      where auth_user_id = v_uid and store_id = p_store_id and is_active = true and role in ('owner', 'admin')
    ) into v_is_allowed;
  end if;

  if not v_is_allowed then raise exception 'ACCESS_DENIED'; end if;

  -- 2. Validar Plan y Límites
  v_plan := get_current_plan(p_store_id);
  v_max_products := (v_plan->>'max_products')::int;
  
  select count(*) into v_total_products from products where store_id = p_store_id;
  if v_total_products >= v_max_products then raise exception 'PLAN_LIMIT_REACHED'; end if;

  -- 3. Insertar y retornar la fila completa
  return query
  insert into products (
    store_id, category_id, name, sku, barcode,
    price, secondary_price, tertiary_price,
    cost_price, tax, has_expiration, status
  )
  values (
    p_store_id, p_category_id, p_name, p_sku, p_barcode,
    coalesce(p_price, 0), p_secondary_price, p_tertiary_price,
    p_cost_price, coalesce(p_tax, 0), p_has_expiration, 'active'
  )
  returning *; -- Retorna todas las columnas (id, created_at, etc.)
end;
$$;


ALTER FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid", "p_barcode" "text", "p_has_expiration" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_sess record;
  v_sale uuid;
  v_business uuid;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_has_exp boolean;
begin
  set local row_security = off;

  -- 👤 Obtener empleado actual validando acceso al store
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 💵 Verificar sesión de caja abierta
  select * into v_sess
  from cash_sessions
  where id = p_cash_session_id
    and status = 'open'
  limit 1;

  if not found then
    raise exception 'CASH_SESSION_NOT_FOUND';
  end if;

  if v_sess.store_id <> p_store_id then
    raise exception 'CASH_SESSION_WRONG_STORE';
  end if;

  -- 🏢 Obtener el negocio asociado a la tienda
  select business_id into v_business
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 🧮 Calcular totales
  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  -- 🧾 Crear la venta principal
  insert into sales (
    business_id,
    store_id,
    cash_register_id,
    cash_session_id,
    employee_id,
    status,
    subtotal,
    discount_total,
    tax_total,
    grand_total,
    currency_code,
    payment_method,
    payment_amount,
    paid_at
  )
  values (
    v_business,
    p_store_id,
    v_sess.cash_register_id,
    p_cash_session_id,
    v_emp.id,
    'completed',
    v_subtotal,
    v_discount,
    v_tax,
    v_total,
    'USD',
    p_method,
    p_amount,
    now()
  )
  returning id into v_sale;

  -- 📦 Crear ítems + descontar inventario
  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);
    v_pname := nullif(v_item->>'name', '');

    -- 🧾 Crear ítem de venta
    insert into sale_items (
      sale_id,
      store_id,
      product_id,
      employee_id,
      name,
      quantity,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale,
      p_store_id,
      v_pid,
      v_emp.id,
      coalesce(v_pname, (select name from products where id = v_pid)),
      v_qty,
      v_price,
      v_disc,
      v_taxamount
    );

    -- 🔍 Saber si el producto maneja vencimiento
    select has_expiration into v_has_exp
    from products
    where id = v_pid;

    -- 📦 Descuento de inventario
    if v_has_exp then
      -- ✅ FEFO (batches + stock_movements + stock_items)
      perform consume_stock_fefo(
        p_store_id,
        v_pid,
        v_qty,
        v_sale
      );
    else
      insert into stock_movements (
        store_id,
        product_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      )
      values (
        p_store_id,
        v_pid,
        'out',
        v_qty,
        'sale',
        'sales',
        v_sale,
        v_emp.id
      );
    end if;

  end loop;

  return v_sale;
end;
$$;


ALTER FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_sess record;
  v_sale uuid;
  v_business uuid;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_has_exp boolean;
  v_sale_date timestamptz;
begin
  set local row_security = off;

  -- 👤 Validar empleado
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 💵 Validar sesión abierta
  select * into v_sess
  from cash_sessions
  where id = p_cash_session_id
    and status = 'open'
  limit 1;

  if not found then
    raise exception 'CASH_SESSION_NOT_FOUND';
  end if;

  if v_sess.store_id <> p_store_id then
    raise exception 'CASH_SESSION_WRONG_STORE';
  end if;

  -- 🏢 Obtener negocio
  select business_id into v_business
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 📅 Fecha inteligente (modo offline)
  v_sale_date := coalesce(p_sale_date, now());

  -- 🧮 Calcular totales
  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  -- 🧾 Crear venta
  insert into sales (
    business_id,
    store_id,
    cash_register_id,
    cash_session_id,
    employee_id,
    status,
    subtotal,
    discount_total,
    tax_total,
    grand_total,
    currency_code,
    payment_method,
    payment_amount,
    money_received,
    paid_at,
    invoice_id,
    sale_date
  )
  values (
    v_business,
    p_store_id,
    v_sess.cash_register_id,
    p_cash_session_id,
    v_emp.id,
    'completed',
    v_subtotal,
    v_discount,
    v_tax,
    v_total,
    'USD',
    p_method,
    p_amount,
    p_money_received,
    v_sale_date,
    p_invoice_id,
    v_sale_date
  )
  returning id into v_sale;

  -- 📦 Ítems + inventario
  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);
    v_pname := nullif(v_item->>'name', '');

    insert into sale_items (
      sale_id,
      store_id,
      product_id,
      employee_id,
      name,
      quantity,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale,
      p_store_id,
      v_pid,
      v_emp.id,
      coalesce(v_pname, (select name from products where id = v_pid)),
      v_qty,
      v_price,
      v_disc,
      v_taxamount
    );

    select has_expiration into v_has_exp
    from products
    where id = v_pid;

    if v_has_exp then
      perform consume_stock_fefo(
        p_store_id,
        v_pid,
        v_qty,
        v_sale
      );
    else
      insert into stock_movements (
        store_id,
        product_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      )
      values (
        p_store_id,
        v_pid,
        'out',
        v_qty,
        'sale',
        'sales',
        v_sale,
        v_emp.id
      );
    end if;

  end loop;

  return v_sale;
end;
$$;


ALTER FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone, "p_is_offline" boolean DEFAULT false, "p_change_amount" numeric DEFAULT 0) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_sess record;
  v_sale uuid;
  v_business uuid;

  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;

  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_has_exp boolean;

  v_sale_date timestamptz;
begin
  set local row_security = off;

  -- 👤 Validar empleado
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 💵 Validar sesión abierta
  select *
  into v_sess
  from cash_sessions
  where id = p_cash_session_id
    and status = 'open'
  limit 1;

  if not found then
    raise exception 'CASH_SESSION_NOT_FOUND';
  end if;

  if v_sess.store_id <> p_store_id then
    raise exception 'CASH_SESSION_WRONG_STORE';
  end if;

  -- 🏢 Obtener business
  select business_id
  into v_business
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 📅 Fecha inteligente (soporte offline real)
  v_sale_date := coalesce(p_sale_date, now());

  -- 🧮 Calcular totales
  for v_item in
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  -- 🧾 Crear venta principal
  insert into sales (
    business_id,
    store_id,
    cash_register_id,
    cash_session_id,
    employee_id,
    status,
    subtotal,
    discount_total,
    tax_total,
    grand_total,
    currency_code,
    payment_method,
    payment_amount,
    money_received,
    change_amount,
    is_offline,
    paid_at,
    invoice_id,
    sale_date
  )
  values (
    v_business,
    p_store_id,
    v_sess.cash_register_id,
    p_cash_session_id,
    v_emp.id,
    'completed',
    v_subtotal,
    v_discount,
    v_tax,
    v_total,
    'USD',
    p_method,
    p_amount,
    p_money_received,
    p_change_amount,
    p_is_offline,
    v_sale_date,
    p_invoice_id,
    v_sale_date
  )
  returning id into v_sale;

  -- 📦 Crear ítems + descontar inventario
  for v_item in
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := coalesce((v_item->>'qty')::numeric, 0);
    v_price := coalesce((v_item->>'unit_price')::numeric, 0);
    v_disc := coalesce((v_item->>'discount')::numeric, 0);
    v_taxamount := coalesce((v_item->>'tax')::numeric, 0);
    v_pname := nullif(v_item->>'name', '');

    -- 🧾 Guardar item
    insert into sale_items (
      sale_id,
      store_id,
      product_id,
      employee_id,
      name,
      quantity,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale,
      p_store_id,
      v_pid,
      v_emp.id,
      coalesce(v_pname, (select name from products where id = v_pid)),
      v_qty,
      v_price,
      v_disc,
      v_taxamount
    );

    -- 🔍 Saber si usa vencimiento
    select has_expiration
    into v_has_exp
    from products
    where id = v_pid;

    -- 📦 Movimiento de inventario
    if v_has_exp then
      perform consume_stock_fefo(
        p_store_id,
        v_pid,
        v_qty,
        v_sale
      );
    else
      insert into stock_movements (
        store_id,
        product_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      )
      values (
        p_store_id,
        v_pid,
        'out',
        v_qty,
        'sale',
        'sales',
        v_sale,
        v_emp.id
      );
    end if;

  end loop;

  return v_sale;
end;
$$;


ALTER FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone, "p_is_offline" boolean, "p_change_amount" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."create_store"("p_business_id" "uuid", "p_store_name" "text" DEFAULT 'Nueva Sucursal'::"text", "p_currency_code" "text" DEFAULT 'USD'::"text", "p_country" "text" DEFAULT 'US'::"text", "p_city" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business record;
  v_plan json;
  v_max_stores int;
  v_current_stores int;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
begin
  -- 🔐 1. Validar autenticación
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏢 2. Validar negocio y propiedad
  select * into v_business
  from business b
  where b.id = p_business_id
    and b.auth_user_id = v_uid
  limit 1;

  if not found then
    raise exception 'BUSINESS_NOT_OWNER';
  end if;

  -- 📧 3. Obtener email del usuario autenticado
  select email into v_email
  from auth.users
  where id = v_uid;

  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  -- 💳 4. Obtener el plan actual del negocio
  select get_current_plan_for_business(p_business_id)
  into v_plan;

  if v_plan is null then
    raise exception 'PLAN_NOT_FOUND';
  end if;

  v_max_stores := coalesce((v_plan->>'max_stores')::int, 1);

  -- 📊 5. Contar tiendas actuales
  select count(*) into v_current_stores
  from stores s
  where s.business_id = p_business_id;

  if v_current_stores >= v_max_stores then
    raise exception 'STORE_LIMIT_REACHED';
  end if;

  -- 🏬 6. Crear nueva tienda
  insert into stores (
    business_id,
    name,
    currency_code,
    country,
    city,
    is_active,
    created_at
  )
  values (
    p_business_id,
    coalesce(p_store_name, 'Nueva Sucursal'),
    coalesce(p_currency_code, 'USD'),
    coalesce(p_country, 'US'),
    p_city,
    true,
    now()
  )
  returning id into v_store_id;

  -- 👑 7. Crear empleado owner en esta tienda
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    v_store_id,
    p_business_id,
    v_uid,
    'Owner',
    v_email,
    'owner',
    true,
    now()
  )
  returning id into v_employee_id;

  -- 💵 8. Crear caja registradora principal
  insert into cash_registers (
    store_id,
    name,
    is_active,
    created_at
  )
  values (
    v_store_id,
    'Caja Principal',
    true,
    now()
  )
  returning id into v_register_id;

  -- 📦 9. Retornar información completa
  return json_build_object(
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'register_id', v_register_id,
    'plan_name', v_plan->>'name',
    'plan_max_stores', v_plan->>'max_stores'
  );
end;
$$;


ALTER FUNCTION "public"."create_store"("p_business_id" "uuid", "p_store_name" "text", "p_currency_code" "text", "p_country" "text", "p_city" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."current_employee_in_store"("p_store_id" "uuid") RETURNS "public"."employees"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_emp employees;
  v_is_owner boolean := false;
  v_owner_email text;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Obtener la tienda
  select * into v_store
  from stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👤 Buscar si el usuario es empleado de la tienda
  select * into v_emp
  from employees e
  where e.auth_user_id = v_uid
    and e.store_id = p_store_id
  limit 1;

  -- ⚠️ Si está inactivo → error
  if found and not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 👑 Si no es empleado, verificar si es owner del negocio
  if not found then
    select exists(
      select 1
      from business b
      where b.id = v_store.business_id
        and b.auth_user_id = v_uid
    ) into v_is_owner;

    if v_is_owner then
      select email into v_owner_email from auth.users where id = v_uid;

      select 
        uuid_generate_v4() as id,
        p_store_id as store_id,
        v_store.business_id as business_id,
        v_uid as auth_user_id,
        'Owner (virtual)' as full_name,
        v_owner_email as email,
        'owner'::employee_role as role,
        null as phone_number,
        null as second_phone_number,
        null as photo_url,
        true as is_active,
        now() as created_at,
        now() as updated_at
      into v_emp;
    else
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;
  end if;

  return v_emp;
end;
$$;


ALTER FUNCTION "public"."current_employee_in_store"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."deactivate_employee"("p_employee_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_business uuid;
begin
  select business_id into v_business from employees where id = p_employee_id;
  if v_business is null then
    raise exception 'Employee not found';
  end if;
  if not app.is_owner(v_business) then
    raise exception 'Only owner can deactivate employees';
  end if;

  update employees set is_active = false where id = p_employee_id;
end;
$$;


ALTER FUNCTION "public"."deactivate_employee"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_cash_register"("p_cash_register_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_self employees;
  v_register cash_registers;
  v_store stores;
begin
  set local row_security = off;

  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then raise exception 'CASH_REGISTER_NOT_FOUND'; end if;

  select * into v_store from stores where id = v_register.store_id;
  if not v_store.is_active then raise exception 'STORE_INACTIVE'; end if;

  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin') then raise exception 'ACCESS_DENIED'; end if;
  if v_self.role = 'admin' and not v_self.is_active then raise exception 'ADMIN_INACTIVE'; end if;

  delete from cash_registers where id = p_cash_register_id;
end;
$$;


ALTER FUNCTION "public"."delete_cash_register"("p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_product"("p_product_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_prod products;
  v_store stores;
  v_self employees;
begin
  set local row_security = off;

  select * into v_prod from products where id = p_product_id;
  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  select * into v_store from stores where id = v_prod.store_id;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  v_self := app.current_employee_in_store(v_store.id);

  if v_self.role = 'owner' or (v_self.role = 'admin' and v_self.is_active) then
    delete from products where id = p_product_id;
  else
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;
end;
$$;


ALTER FUNCTION "public"."delete_product"("p_product_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."edit_cash_register"("p_cash_register_id" "uuid", "p_name" "text") RETURNS "public"."cash_registers"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_self employees;
  v_store stores;
  v_register cash_registers;
begin
  set local row_security = off;

  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then raise exception 'CASH_REGISTER_NOT_FOUND'; end if;

  select * into v_store from stores where id = v_register.store_id;
  if not v_store.is_active then raise exception 'STORE_INACTIVE'; end if;

  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin') then raise exception 'ACCESS_DENIED'; end if;
  if v_self.role = 'admin' and not v_self.is_active then raise exception 'ADMIN_INACTIVE'; end if;

  update cash_registers
  set name = p_name,
      updated_at = now()
  where id = p_cash_register_id
  returning * into v_register;

  return v_register;
end;
$$;


ALTER FUNCTION "public"."edit_cash_register"("p_cash_register_id" "uuid", "p_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."edit_product"("p_product_id" "uuid", "p_name" "text" DEFAULT NULL::"text", "p_sku" "text" DEFAULT NULL::"text", "p_category_id" "uuid" DEFAULT NULL::"uuid", "p_price" numeric DEFAULT NULL::numeric, "p_secondary_price" numeric DEFAULT NULL::numeric, "p_tertiary_price" numeric DEFAULT NULL::numeric, "p_cost_price" numeric DEFAULT NULL::numeric, "p_barcode" "text" DEFAULT NULL::"text", "p_tax" numeric DEFAULT NULL::numeric) RETURNS SETOF "public"."products"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_prod products;
  v_store stores;
  v_self employees;
begin
  set local row_security = off;

  -- 1. validar producto
  select * into v_prod from products where id = p_product_id;
  if not found then raise exception 'producto_no_encontrado'; end if;

  -- 2. validar tienda
  select * into v_store from stores where id = v_prod.store_id;
  if not found then raise exception 'tienda_no_encontrada'; end if;

  -- 3. validar permisos
  v_self := app.current_employee_in_store(v_store.id);
  if not v_self.is_active then raise exception 'empleado_inactivo'; end if;
  if v_self.role not in ('owner', 'admin') then raise exception 'acceso_denegado_rol_insuficiente'; end if;

  -- 4. actualizar producto
  return query
  update products
  set
    name = coalesce(p_name, name), -- nombre siempre requerido, usamos coalesce
    sku = p_sku,                   -- sin coalesce para permitir null
    barcode = p_barcode,           -- sin coalesce para permitir null
    category_id = p_category_id,   -- sin coalesce
    price = coalesce(p_price, price),
    secondary_price = p_secondary_price,
    tertiary_price = p_tertiary_price,
    cost_price = p_cost_price,
    tax = coalesce(p_tax, tax),
    updated_at = now()
  where id = p_product_id
  returning *;
end;
$$;


ALTER FUNCTION "public"."edit_product"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."edit_store"("p_store_id" "uuid", "p_name" "text" DEFAULT NULL::"text", "p_address" "text" DEFAULT NULL::"text", "p_phone" "text" DEFAULT NULL::"text", "p_logo_url" "text" DEFAULT NULL::"text", "p_currency_code" "text" DEFAULT NULL::"text") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_updated stores;
begin
  set local row_security = off;

  -- 🧩 Obtener contexto
  v_self := app.current_employee_in_store(p_store_id);

  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  if v_self.role <> 'owner' then
    raise exception 'ONLY_OWNER_CAN_EDIT_STORE';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- Actualización
  update stores
  set
    name = coalesce(p_name, name),
    address = coalesce(p_address, address),
    phone = coalesce(p_phone, phone),
    logo_url = coalesce(p_logo_url, logo_url),
    currency_code = coalesce(p_currency_code, currency_code),
    updated_at = now()
  where id = p_store_id
  returning * into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'name', v_updated.name,
    'address', v_updated.address,
    'phone', v_updated.phone,
    'logo_url', v_updated.logo_url,
    'currency_code', v_updated.currency_code,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at
  );
end;
$$;


ALTER FUNCTION "public"."edit_store"("p_store_id" "uuid", "p_name" "text", "p_address" "text", "p_phone" "text", "p_logo_url" "text", "p_currency_code" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."enforce_cash_register_limit"("p_business_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_plan json;
  v_max_registers int;
  v_total int;
  v_disabled int := 0;
begin
  set local row_security = off;

  -- 🔍 Obtener plan actual del negocio
  v_plan := get_current_plan_for_business(p_business_id);
  v_max_registers := (v_plan->>'max_registers')::int;

  -- 📏 Valor por defecto si el plan no tiene límite definido
  if v_max_registers is null or v_max_registers <= 0 then
    v_max_registers := 1;
  end if;

  -- 🧮 Contar cajas activas
  select count(*) into v_total
  from cash_registers cr
  join stores s on s.id = cr.store_id
  where s.business_id = p_business_id
    and cr.is_active = true;

  raise notice '💵 total cajas activas = %, límite = %', v_total, v_max_registers;

  -- 🚫 Desactivar cajas si excede el límite
  if v_total > v_max_registers then
    update cash_registers
    set is_active = false,
        updated_at = now()
    where id in (
      select cr.id
      from cash_registers cr
      join stores s on s.id = cr.store_id
      where s.business_id = p_business_id
        and cr.is_active = true
      order by cr.created_at desc
      limit (v_total - v_max_registers)
    );

    get diagnostics v_disabled = row_count;
    raise notice '🧯 cajas desactivadas = %', v_disabled;
  end if;

  -- ✅ Respuesta
  return json_build_object(
    'status', 'success',
    'max_allowed', v_max_registers,
    'total_before', v_total,
    'deactivated', coalesce(v_disabled, 0),
    'message', format(
      'Se desactivaron %s cajas para cumplir el límite del plan (%s).',
      coalesce(v_disabled, 0), v_max_registers
    )
  );
end;
$$;


ALTER FUNCTION "public"."enforce_cash_register_limit"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."enforce_employee_limit"("p_business_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_plan json;
  v_max_employees int;
  v_total int;
  v_disabled int := 0;
begin
  set local row_security = off;

  -- 💳 Obtener plan actual sin auth.uid
  v_plan := get_current_plan_for_business(p_business_id);
  v_max_employees := (v_plan->>'max_employees')::int;

  if v_max_employees is null or v_max_employees <= 0 then
    v_max_employees := 1; -- fallback mínimo
  end if;

  select count(*) into v_total
  from employees
  where business_id = p_business_id
    and is_active = true;

  raise notice '👥 total activos = %, límite = %', v_total, v_max_employees;

  if v_total > v_max_employees then
    -- 🔥 Desactivar los más recientes que excedan el límite
    update employees
    set is_active = false,
        updated_at = now()
    where id in (
      select id
      from employees
      where business_id = p_business_id
        and is_active = true
        and role <> 'owner'
      order by created_at desc
      limit (v_total - v_max_employees)
    );

    get diagnostics v_disabled = row_count;
    raise notice '🚫 desactivados = %', v_disabled;
  end if;

  return json_build_object(
    'status', 'success',
    'max_allowed', v_max_employees,
    'total_before', v_total,
    'deactivated', coalesce(v_disabled, 0),
    'message', format(
      'Se desactivaron %s empleados para cumplir el límite del plan (%s).',
      coalesce(v_disabled, 0), v_max_employees
    )
  );
end;
$$;


ALTER FUNCTION "public"."enforce_employee_limit"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."enforce_plan_limits"("p_business_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_plan json;
  v_max_stores int;
  v_max_employees int;
  v_max_registers int;

  v_total_stores int;
  v_disabled_stores int := 0;
  v_disabled_employees int := 0;
  v_disabled_registers int := 0;

  v_temp int := 0;
  v_store stores;
begin
  set local row_security = off;

  -- 💳 Obtener plan actual del negocio
  v_plan := get_current_plan_for_business(p_business_id);
  v_max_stores     := coalesce((v_plan->>'max_stores')::int, 1);
  v_max_employees  := coalesce((v_plan->>'max_employees')::int, 1);
  v_max_registers  := coalesce((v_plan->>'max_cash_registers')::int, 1);

  -- 🏪 1️⃣ Validar tiendas activas
  select count(*) into v_total_stores
  from stores
  where business_id = p_business_id
    and is_active = true;

  raise notice '🏬 Tiendas activas = %, límite = %', v_total_stores, v_max_stores;

  if v_total_stores > v_max_stores then
    -- 🔥 Desactivar las más recientes hasta dejar solo el límite
    update stores
    set is_active = false,
        updated_at = now()
    where id in (
      select id
      from stores
      where business_id = p_business_id
        and is_active = true
      order by created_at desc
      limit (v_total_stores - v_max_stores)
    );

    get diagnostics v_temp = row_count;
    v_disabled_stores := v_disabled_stores + v_temp;

    raise notice '🚫 Tiendas desactivadas = %', v_temp;
  end if;

  -- 🌀 Mantener la lógica de empleados y cajas (sin tocar)
  for v_store in
    select * from stores where business_id = p_business_id
  loop
    declare
      v_total_employees int;
      v_total_registers int;
    begin
      -- 👥 Límite de empleados
      select count(*) into v_total_employees
      from employees e
      where e.store_id = v_store.id
        and e.is_active = true;

      if v_total_employees > v_max_employees then
        update employees
        set is_active = false,
            updated_at = now()
        where id in (
          select id
          from employees
          where store_id = v_store.id
            and is_active = true
            and role <> 'owner'
          order by created_at desc
          offset v_max_employees
        );
        get diagnostics v_temp = row_count;
        v_disabled_employees := v_disabled_employees + v_temp;
      end if;

      -- 💵 Límite de cajas
      select count(*) into v_total_registers
      from cash_registers cr
      where cr.store_id = v_store.id
        and cr.is_active = true;

      if v_total_registers > v_max_registers then
        update cash_registers
        set is_active = false,
            updated_at = now()
        where id in (
          select id
          from cash_registers
          where store_id = v_store.id
            and is_active = true
          order by created_at desc
          offset v_max_registers
        );
        get diagnostics v_temp = row_count;
        v_disabled_registers := v_disabled_registers + v_temp;
      end if;
    end;
  end loop;

  -- ✅ Retornar resumen
  return json_build_object(
    'status', 'success',
    'business_id', p_business_id,
    'deactivated', json_build_object(
      'stores', v_disabled_stores,
      'employees', v_disabled_employees,
      'registers', v_disabled_registers
    ),
    'message', format(
      'Desactivadas %s tiendas que superaban el límite (%s).',
      v_disabled_stores, v_max_stores
    )
  );
end;
$$;


ALTER FUNCTION "public"."enforce_plan_limits"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_active_subscription"() RETURNS TABLE("subscription_id" "uuid", "plan_id" "uuid", "plan_name" "text", "monthly_price" numeric, "yearly_price" numeric, "status" "text", "current_period_start" timestamp with time zone, "current_period_end" timestamp with time zone, "trial_start" timestamp with time zone, "trial_end" timestamp with time zone, "canceled_at" timestamp with time zone, "support_level" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_is_owner boolean := false;
  v_emp employees;
begin
  ------------------------------------------------------------------
  -- 🧠 Validar autenticación
  ------------------------------------------------------------------
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  ------------------------------------------------------------------
  -- 🧩 Obtener negocio asociado (dueño o empleado)
  ------------------------------------------------------------------
  select b.id into v_business_id
  from business b
  where b.auth_user_id = v_uid
  limit 1;

  if v_business_id is not null then
    v_is_owner := true;
  else
    select e.* into v_emp
    from employees e
    where e.auth_user_id = v_uid
      and e.is_active = true
    limit 1;

    if v_emp.business_id is null then
      raise exception 'EMPLOYEE_NOT_FOUND';
    end if;

    v_business_id := v_emp.business_id;
  end if;

  if not v_is_owner then
    raise exception 'ACCESS_DENIED: Solo el dueño puede ver su suscripción.';
  end if;

  ------------------------------------------------------------------
  -- 📦 Retornar suscripción activa más reciente
  ------------------------------------------------------------------
  return query
  select
    s.id as subscription_id,
    p.id as plan_id,
    p.name as plan_name,
    p.monthly_price,
    p.yearly_price,
    s.status,
    s.current_period_start,
    s.current_period_end,
    s.trial_start,
    s.trial_end,
    s.canceled_at,
    p.support_level
  from subscriptions s
  join plans p on s.plan_id = p.id
  where s.business_id = v_business_id
  order by s.current_period_end desc
  limit 1;

end;
$$;


ALTER FUNCTION "public"."get_active_subscription"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid") RETURNS TABLE("batch_id" "uuid", "product_id" "uuid", "expiration_date" "date", "quantity" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  return query
  select
    b.id,
    b.product_id,
    b.expiration_date::date,
    b.quantity
  from product_batches b
  where b.store_id = p_store_id
    and b.quantity > 0
  order by b.expiration_date asc;
end;
$$;


ALTER FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid", "p_product_id" "uuid" DEFAULT NULL::"uuid") RETURNS TABLE("batch_id" "uuid", "product_id" "uuid", "expiration_date" "date", "quantity" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  -- Desactivar RLS localmente para la consulta si es necesario
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  return query
  select
    b.id,
    b.product_id,
    b.expiration_date::date,
    b.quantity
  from product_batches b
  where b.store_id = p_store_id
    and (p_product_id is null or b.product_id = p_product_id) -- Filtro dinámico
    and b.quantity > 0
  order by b.expiration_date asc;
end;
$$;


ALTER FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid", "p_product_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_billing_tiers"("p_country_code" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
declare
  v_country text := upper(coalesce(p_country_code, 'US'));
begin
  if v_country not in ('US','CO') then
    raise exception 'ERROR_UNSUPPORTED_COUNTRY';
  end if;

  return (
    select jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'code', t.code,
        'name', t.name,
        'description', t.description,
        'billing_interval', t.billing_interval,
        'entitlements', t.entitlements,
        'price', coalesce(t.pricing_matrix -> v_country, '{}'::jsonb),
        'is_contact_sales', t.is_contact_sales,
        'is_active', t.is_active
      )
      order by
        case t.code
          when 'starter' then 1
          when 'business' then 2
          when 'enterprise' then 3
          else 99
        end
    )
    from public.billing_tiers t
    where t.is_active = true
  );
end;
$$;


ALTER FUNCTION "public"."get_billing_tiers"("p_country_code" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean DEFAULT false, "p_environment" "text" DEFAULT 'live'::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
declare
  v_country text := upper(coalesce(p_country_code, 'US'));
  v_include boolean := coalesce(p_include_stripe_ids, false);
  v_env text := lower(coalesce(p_environment, 'live'));
begin
  if v_country not in ('US','CO') then
    raise exception 'ERROR_UNSUPPORTED_COUNTRY';
  end if;

  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  return (
    select jsonb_agg(
      jsonb_build_object(
        'id', t.id,
        'code', t.code,
        'name', t.name,
        'description', t.description,
        'billing_interval', t.billing_interval,
        'entitlements', t.entitlements,
        'price', coalesce(t.pricing_matrix -> v_country, '{}'::jsonb),
        'is_contact_sales', t.is_contact_sales,
        'is_active', t.is_active,

        -- Stripe IDs: solo si se piden y solo para el env solicitado
        'stripe', case
          when v_include then jsonb_build_object(
            'environment', v_env,
            'product_id', nullif(t.stripe_config -> v_env ->> 'product_id', ''),
            'price_id', nullif(t.stripe_config -> v_env ->> 'price_id', '')
          )
          else null
        end
      )
      order by
        case t.code
          when 'starter' then 1
          when 'business' then 2
          when 'enterprise' then 3
          else 99
        end
    )
    from public.billing_tiers t
    where t.is_active = true
  );
end;
$$;


ALTER FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean, "p_environment" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_cash_register_by_id"("p_store_id" "uuid", "p_cash_register_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_register cash_registers;
  v_result json;
begin
  set local row_security = off;

  -- 🔍 Obtener empleado actual en la tienda
  v_self := app.current_employee_in_store(p_store_id);

  -- 🔍 Verificar la tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 🔍 Obtener la caja específica
  select *
  into v_register
  from cash_registers
  where id = p_cash_register_id
    and store_id = p_store_id
  limit 1;

  if not found then
    raise exception 'REGISTER_NOT_FOUND';
  end if;

  -- 🛡️ Aplicar reglas según rol
  if v_self.role in ('owner', 'admin') then
    if v_self.role = 'admin' and not v_self.is_active then
      raise exception 'ADMIN_INACTIVE';
    end if;

    v_result := json_build_object(
      'id', v_register.id,
      'store_id', v_register.store_id,
      'name', v_register.name,
      'is_active', v_register.is_active,
      'created_at', v_register.created_at,
      'updated_at', v_register.updated_at
    );

  elsif v_self.role = 'cashier' then
    -- Cajero solo puede acceder a cajas activas
    if not v_register.is_active then
      raise exception 'ACCESS_DENIED';
    end if;

    v_result := json_build_object(
      'id', v_register.id,
      'store_id', v_register.store_id,
      'name', v_register.name,
      'is_active', v_register.is_active,
      'created_at', null,
      'updated_at', null
    );
  else
    raise exception 'ACCESS_DENIED';
  end if;

  return v_result;
end;
$$;


ALTER FUNCTION "public"."get_cash_register_by_id"("p_store_id" "uuid", "p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_cash_registers_by_employee"("p_store_id" "uuid") RETURNS TABLE("id" "uuid", "name" "text", "is_active" boolean, "store_id" "uuid", "created_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  -- 👤 Validar empleado autenticado
  select * into v_emp
  from app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  -- 💵 Devolver solo las cajas activas de esa tienda
  return query
  select
    c.id,
    c.name,
    c.is_active,
    c.store_id,
    c.created_at
  from public.cash_registers c
  where c.store_id = v_emp.store_id
    and c.is_active = true   -- 🔹 Solo cajas activas
  order by c.created_at asc;
end;
$$;


ALTER FUNCTION "public"."get_cash_registers_by_employee"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_current_plan"("p_store_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_business_id uuid;
  v_sub record;
  v_plan record;
begin
  set local row_security = off;

  -- 🧩 1️⃣ Validar parámetro
  if p_store_id is null then
    raise exception 'STORE_ID_REQUIRED: Debes proporcionar el ID de la tienda';
  end if;

  -- 🏬 2️⃣ Obtener business_id desde la tienda
  select s.business_id
  into v_business_id
  from stores s
  where s.id = p_store_id
  limit 1;

  if v_business_id is null then
    raise exception 'STORE_NOT_FOUND: No se encontró la tienda especificada';
  end if;

  -- 💳 3️⃣ Obtener suscripción activa del negocio
  select *
  into v_sub
  from subscriptions s
  where s.business_id = v_business_id
    and s.status in ('active', 'trialing', 'past_due', 'free')
  order by s.created_at desc
  limit 1;

  if not found then
    raise exception 'NO_SUBSCRIPTION: No se encontró una suscripción activa para este negocio';
  end if;

  -- 📦 4️⃣ Obtener plan asociado
  select *
  into v_plan
  from plans p
  where p.id = (v_sub.plan_id)::uuid
  limit 1;

  if not found then
    raise exception 'PLAN_NOT_FOUND: No se encontró el plan asociado a la suscripción';
  end if;

  -- 🧾 5️⃣ Retornar plan (válido para esta tienda)
  return json_build_object(
    'id', v_plan.id,
    'name', v_plan.name,
    'description', v_plan.description,
    'monthly_price', v_plan.monthly_price,
    'yearly_price', v_plan.yearly_price,
    'max_cash_registers', v_plan.max_cash_registers,
    'max_employees', v_plan.max_employees,
    'max_categories', v_plan.max_categories,
    'max_products', v_plan.max_products,
    'max_stock_movements', v_plan.max_stock_movements,
    'max_sales_per_month', v_plan.max_sales_per_month,
    'support_level', v_plan.support_level,
    'employee_photo', v_plan.employee_photo,
    'product_image', v_plan.product_image,
    'employee_cards', v_plan.employee_cards,
    'watermark_free_receipts', v_plan.watermark_free_receipts,
    'created_at', v_plan.created_at
  );
end;
$$;


ALTER FUNCTION "public"."get_current_plan"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_current_plan_for_business"("p_business_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_sub record;
  v_plan record;
begin
  set local row_security = off;

  -- 🧠 Obtener la suscripción activa del negocio
  select *
  into v_sub
  from subscriptions s
  where s.business_id = p_business_id
    and s.status in ('active', 'trialing', 'past_due', 'free')
  order by s.created_at desc
  limit 1;

  if not found then
    raise exception 'NO_SUBSCRIPTION: No se encontró una suscripción activa para este negocio';
  end if;

  -- 💳 Obtener el plan asociado
  select *
  into v_plan
  from plans p
  where p.id = (v_sub.plan_id)::uuid
  limit 1;

  if not found then
    raise exception 'PLAN_NOT_FOUND: No se encontró el plan asociado a la suscripción';
  end if;

  return json_build_object(
    'id', v_plan.id,
    'name', v_plan.name,
    'max_stores', v_plan.max_stores,
    'max_cash_registers', v_plan.max_cash_registers,
    'max_employees', v_plan.max_employees,
    'max_categories', v_plan.max_categories,
    'max_products', v_plan.max_products,
    'max_stock_movements', v_plan.max_stock_movements,
    'max_sales_per_month', v_plan.max_sales_per_month,
    'employee_photo', v_plan.employee_photo,
    'product_image', v_plan.product_image,
    'employee_cards', v_plan.employee_cards,
    'watermark_free_receipts', v_plan.watermark_free_receipts
  );
end;
$$;


ALTER FUNCTION "public"."get_current_plan_for_business"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_employee_for_edit"("p_employee_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_target employees;
  v_result json;
begin
  set local row_security = off;

  select * into v_target
  from employees
  where id = p_employee_id
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  v_self := app.current_employee_in_store(v_target.store_id);

  if v_self.role <> 'owner' then
    raise exception 'ACCESS_NOT_OWNER';
  end if;

  if v_target.role = 'owner' then
    raise exception 'ACTION_CANNOT_EDIT_OWNER';
  end if;

  select json_build_object(
    'id', v_target.id,
    'full_name', v_target.full_name,
    'email', v_target.email,
    'phone_number', v_target.phone_number,
    'second_phone_number', v_target.second_phone_number,
    'requieres_pin_cash_register', v_target.requieres_pin_cash_register,
    'role', v_target.role,
    'is_active', v_target.is_active,
    'store_id', v_target.store_id,
    'business_id', v_target.business_id
  )
  into v_result;

  return v_result;
end;
$$;


ALTER FUNCTION "public"."get_employee_for_edit"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_expired_batches"("p_store_id" "uuid") RETURNS TABLE("batch_id" "uuid", "product_id" "uuid", "product_name" "text", "expiration_date" "date", "quantity" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  return query
  select
    b.id as batch_id,
    b.product_id,
    p.name as product_name,
    b.expiration_date::date as expiration_date, -- ✅ CAST
    b.quantity
  from product_batches b
  join products p on p.id = b.product_id
  where b.store_id = p_store_id
    and b.expiration_date::date < current_date
    and b.quantity > 0
  order by b.expiration_date asc;
end;
$$;


ALTER FUNCTION "public"."get_expired_batches"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_expiring_batches"("p_store_id" "uuid", "p_days" integer DEFAULT 7) RETURNS TABLE("batch_id" "uuid", "product_id" "uuid", "product_name" "text", "expiration_date" "date", "quantity" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  return query
  select
    b.id as batch_id,
    b.product_id,
    p.name as product_name,
    b.expiration_date::date as expiration_date,
    b.quantity
  from product_batches b
  join products p on p.id = b.product_id
  where b.store_id = p_store_id
    and b.quantity > 0
    and b.expiration_date::date >= current_date
    and b.expiration_date::date <= (current_date + p_days)
  order by b.expiration_date asc
  limit 12;
end;
$$;


ALTER FUNCTION "public"."get_expiring_batches"("p_store_id" "uuid", "p_days" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_monthly_plan_changes"("p_business_id" "uuid") RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  changes_count int;
  start_of_month timestamptz;
begin
  -- 🗓 Primer día del mes actual
  start_of_month := date_trunc('month', now());

  select count(*) into changes_count
  from subscription_history
  where business_id = p_business_id
    and changed_at >= start_of_month
    and change_type in ('upgrade', 'downgrade', 'plan_change');

  return changes_count;
end;
$$;


ALTER FUNCTION "public"."get_monthly_plan_changes"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_monthly_sales_comparison"("p_store_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  -- Date periods
  v_current_start timestamptz := date_trunc('month', now());
  v_current_end timestamptz := (date_trunc('month', now()) + interval '1 month') - interval '1 second';
  v_prev_start timestamptz := date_trunc('month', now() - interval '1 month');
  v_prev_end timestamptz := date_trunc('month', now()) - interval '1 second';

  -- Current totals
  v_total_sales numeric := 0;
  v_products_sold numeric := 0;
  v_profit numeric := 0;
  v_best record;

  -- Previous totals
  v_prev_total_sales numeric := 0;
  v_prev_products_sold numeric := 0;
  v_prev_profit numeric := 0;

  -- Percentage differences
  v_sales_change numeric := 0;
  v_products_change numeric := 0;
  v_profit_change numeric := 0;
  v_self employees;
begin
  set local row_security = off;

  v_self := app.current_employee_in_store(p_store_id);

if v_self.id is null then
  raise exception 'ACCESS_DENIED_NOT_IN_STORE';
end if;

if not v_self.is_active then
  raise exception 'EMPLOYEE_INACTIVE';
end if;

if v_self.role not in ('owner', 'admin') then
  raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
end if;


  -- 💰 Total sales this month
  select coalesce(sum(grand_total),0)
  into v_total_sales
  from sales
  where store_id = p_store_id
    and status = 'completed'
    and created_at between v_current_start and v_current_end;

  -- 💰 Total sales last month
  select coalesce(sum(grand_total),0)
  into v_prev_total_sales
  from sales
  where store_id = p_store_id
    and status = 'completed'
    and created_at between v_prev_start and v_prev_end;

  -- 📦 Products sold this month
  select coalesce(sum(si.quantity),0)
  into v_products_sold
  from sale_items si
  join sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  -- 📦 Products sold last month
  select coalesce(sum(si.quantity),0)
  into v_prev_products_sold
  from sale_items si
  join sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  -- 🏷 Best-selling product this month
  select p.name as product_name,
         sum(si.quantity) as total_qty
  into v_best
  from sale_items si
  join products p on p.id = si.product_id
  join sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end
  group by p.name
  order by total_qty desc
  limit 1;

  -- 💸 Profit this month
  select coalesce(sum((si.unit_price - coalesce(p.cost_price,0)) * si.quantity),0)
  into v_profit
  from sale_items si
  join products p on p.id = si.product_id
  join sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  -- 💸 Profit last month
  select coalesce(sum((si.unit_price - coalesce(p.cost_price,0)) * si.quantity),0)
  into v_prev_profit
  from sale_items si
  join products p on p.id = si.product_id
  join sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  -- 📈 Calculate percentage changes
  v_sales_change := case when v_prev_total_sales > 0 then ((v_total_sales - v_prev_total_sales) / v_prev_total_sales) * 100 else 0 end;
  v_products_change := case when v_prev_products_sold > 0 then ((v_products_sold - v_prev_products_sold) / v_prev_products_sold) * 100 else 0 end;
  v_profit_change := case when v_prev_profit > 0 then ((v_profit - v_prev_profit) / v_prev_profit) * 100 else 0 end;

  -- 📋 Return summary JSON
  return json_build_object(
  'total_sales', json_build_object(
    'value', v_total_sales,
    'change_percent', round(v_sales_change, 1),
    'trend', case 
               when v_sales_change >= 0 
               then 'SALES_UP' 
               else 'SALES_DOWN' 
             end,
    'description', 'MONTH_COMPARISON'
  ),
  'products_sold', json_build_object(
    'value', v_products_sold,
    'change_percent', round(v_products_change, 1),
    'trend', case 
               when v_products_change >= 0 
               then 'PRODUCTS_UP' 
               else 'PRODUCTS_DOWN' 
             end,
    'description', 'MONTH_COMPARISON'
  ),
  'best_selling_product', json_build_object(
    'name', coalesce(v_best.product_name, 'NO_SALES'),
    'quantity', coalesce(v_best.total_qty, 0),
    'trend', 'BEST_SELLING_THIS_MONTH',
    'description', 'HIGHEST_INVENTORY_TURNOVER'
  ),
  'total_profit', json_build_object(
    'value', v_profit,
    'change_percent', round(v_profit_change, 1),
    'trend', case 
               when v_profit_change >= 0 
               then 'PROFIT_UP' 
               else 'PROFIT_DOWN' 
             end,
    'description', 'PROFIT_MARGIN_COMPARISON'
  ),
  'period', to_char(v_current_start, 'YYYY-MM')
);
end;
$$;


ALTER FUNCTION "public"."get_monthly_sales_comparison"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text" DEFAULT 'live'::"text", "p_include_stripe_ids" boolean DEFAULT false) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app'
    AS $$
declare
  v_emp public.employees;
  v_sub public.account_subscriptions;
  v_tier public.billing_tiers;

  v_country text;
  v_currency text;
  v_price jsonb;

  v_env text := lower(coalesce(p_environment, 'live'));
  v_include boolean := coalesce(p_include_stripe_ids, false);

  v_stripe jsonb := null;
begin
  if auth.uid() is null then
    raise exception 'ERROR_AUTH_NOT_AUTHENTICATED';
  end if;

  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  set local row_security = off;

  v_emp := app.get_authed_employee(p_employee_id);

  if v_emp.role::text <> 'owner' then
    raise exception 'ERROR_NOT_OWNER';
  end if;

  select s.country, s.currency_code
    into v_country, v_currency
  from public.stores s
  where s.business_id = v_emp.business_id
    and s.is_active = true
  order by s.created_at asc
  limit 1;

  if v_country is null then
    v_country := 'US';
    v_currency := 'USD';
  end if;

  -- Buscar suscripción del owner en el env solicitado
  select s.*
    into v_sub
  from public.account_subscriptions s
  where s.account_id = auth.uid()
    and s.environment = v_env
  limit 1;

  -- ===== CASO STARTER VIRTUAL =====
  if v_sub.id is null then
    select t.*
      into v_tier
    from public.billing_tiers t
    where t.code = 'starter'
      and t.is_active = true
    limit 1;

    if v_tier.id is null then
      raise exception 'ERROR_TIER_STARTER_NOT_FOUND';
    end if;

    v_price := coalesce(v_tier.pricing_matrix -> v_country, '{}'::jsonb);

    if v_include then
      v_stripe := jsonb_build_object(
        'environment', v_env,
        'product_id', nullif(v_tier.stripe_config -> v_env ->> 'product_id', ''),
        'price_id', nullif(v_tier.stripe_config -> v_env ->> 'price_id', '')
      );
    end if;

    return jsonb_build_object(
      'business_id', v_emp.business_id,

      'subscription', jsonb_build_object(
        'id', null,
        'account_id', auth.uid(),
        'status', 'starter',
        'environment', v_env,
        'provider', 'stripe',
        'provider_customer_id', null,
        'provider_subscription_id', null
      ),

      'tier', jsonb_build_object(
        'id', v_tier.id,
        'code', v_tier.code,
        'name', v_tier.name,
        'description', v_tier.description,
        'billing_interval', v_tier.billing_interval,
        'entitlements', v_tier.entitlements,
        'price', v_price,
        'country', v_country,
        'currency', v_currency,
        'is_contact_sales', v_tier.is_contact_sales,
        'stripe', v_stripe
      )
    );
  end if;

  -- ===== CASO SUSCRIPCIÓN REAL =====
  select t.*
    into v_tier
  from public.billing_tiers t
  where t.id = v_sub.billing_tier_id
  limit 1;

  if v_tier.id is null then
    raise exception 'ERROR_TIER_NOT_FOUND';
  end if;

  v_price := coalesce(v_tier.pricing_matrix -> v_country, '{}'::jsonb);

  if v_include then
    v_stripe := jsonb_build_object(
      'environment', v_env,
      'product_id', nullif(v_tier.stripe_config -> v_env ->> 'product_id', ''),
      'price_id', nullif(v_tier.stripe_config -> v_env ->> 'price_id', '')
    );
  end if;

  return jsonb_build_object(
    'business_id', v_emp.business_id,

    'subscription', jsonb_build_object(
      'id', v_sub.id,
      'account_id', v_sub.account_id,
      'status', v_sub.status,
      'environment', v_sub.environment,
      'provider', v_sub.provider,
      'provider_customer_id', v_sub.provider_customer_id,
      'provider_subscription_id', v_sub.provider_subscription_id,
      'currency', v_sub.currency,
      'trial_start', v_sub.trial_start,
      'trial_end', v_sub.trial_end,
      'trial_used', v_sub.trial_used,
      'current_period_start', v_sub.current_period_start,
      'current_period_end', v_sub.current_period_end,
      'cancel_at_period_end', v_sub.cancel_at_period_end,
      'cancel_at', v_sub.cancel_at,
      'canceled_at', v_sub.canceled_at,
      'previous', jsonb_build_object(
        'billing_tier_id', v_sub.previous_billing_tier_id,
        'status', v_sub.previous_status,
        'period_end', v_sub.previous_period_end,
        'changed_at', v_sub.previous_changed_at
      )
    ),

    'tier', jsonb_build_object(
      'id', v_tier.id,
      'code', v_tier.code,
      'name', v_tier.name,
      'description', v_tier.description,
      'billing_interval', v_tier.billing_interval,
      'entitlements', v_tier.entitlements,
      'price', v_price,
      'country', v_country,
      'currency', v_currency,
      'is_contact_sales', v_tier.is_contact_sales,
      'stripe', v_stripe
    )
  );
end;
$$;


ALTER FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text", "p_include_stripe_ids" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp public.employees;
  v_store public.stores;

  v_sub public.subscriptions;
  v_plan public.plans;

  u_stores int := 0;
  u_employees int := 0;
  u_registers int := 0;
  u_categories int := 0;
  u_products int := 0;

  v_status text := 'free';
  v_is_active boolean := true;
begin
  -- Solo owner (billing/settings)
  v_emp := public.require_owner_session(p_store_id, p_employee_id);

  select * into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if v_store.id is null then
    raise exception 'STORE_NOT_FOUND';
  end if;

  select * into v_sub
  from public.subscriptions s
  where s.business_id = v_store.business_id
  limit 1;

  if v_sub.id is not null then
    v_status := v_sub.status;
    v_is_active := (v_sub.status = any(array['active','trialing','past_due','free']));

    select * into v_plan
    from public.plans p
    where p.id = v_sub.plan_id
    limit 1;
  end if;

  -- USAGE (por business)
  select count(*) into u_stores
  from public.stores s
  where s.business_id = v_store.business_id
    and s.is_active = true;

  select count(*) into u_employees
  from public.employees e
  join public.stores s on s.id = e.store_id
  where s.business_id = v_store.business_id
    and e.is_active = true
    and e.is_fired = false;

  select count(*) into u_registers
  from public.cash_registers cr
  join public.stores s on s.id = cr.store_id
  where s.business_id = v_store.business_id
    and cr.is_active = true;

  select count(*) into u_categories
  from public.categories c
  join public.stores s on s.id = c.store_id
  where s.business_id = v_store.business_id
    and c.is_active = true;

  select count(*) into u_products
  from public.products p
  join public.stores s on s.id = p.store_id
  where s.business_id = v_store.business_id;

  return jsonb_build_object(
    'business_id', v_store.business_id,
    'store_id', v_store.id,
    'status', v_status,
    'is_active', v_is_active,
    'usage', jsonb_build_object(
      'stores', u_stores,
      'employees', u_employees,
      'cash_registers', u_registers,
      'categories', u_categories,
      'products', u_products
    ),
    'limits', case when v_plan.id is null then null else jsonb_build_object(
      'max_stores', v_plan.max_stores,
      'max_employees', v_plan.max_employees,
      'max_cash_registers', v_plan.max_cash_registers,
      'max_categories', v_plan.max_categories,
      'max_products', v_plan.max_products,
      'max_stock_movements', v_plan.max_stock_movements,
      'max_sales_per_month', v_plan.max_sales_per_month
    ) end,
    'remaining', case when v_plan.id is null then null else jsonb_build_object(
      'stores', case when v_plan.max_stores is null then null else v_plan.max_stores - u_stores end,
      'employees', case when v_plan.max_employees is null then null else v_plan.max_employees - u_employees end,
      'cash_registers', case when v_plan.max_cash_registers is null then null else v_plan.max_cash_registers - u_registers end,
      'categories', case when v_plan.max_categories is null then null else v_plan.max_categories - u_categories end,
      'products', case when v_plan.max_products is null then null else v_plan.max_products - u_products end
    ) end
  );
end;
$$;


ALTER FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_open_cash_session"("p_store_id" "uuid", "p_cash_register_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_register cash_registers;
  v_session record;
begin
  set local row_security = off;

  -- 1️⃣ Validar empleado autenticado en la tienda
  select * into v_emp
  from app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 2️⃣ Validar caja
  select * into v_register
  from public.cash_registers
  where id = p_cash_register_id
    and store_id = p_store_id
    and is_active = true;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  -- 3️⃣ Obtener la sesión abierta (si existe)
  select cs.*, e.full_name as opened_by_name, e.role as opened_by_role
  into v_session
  from public.cash_sessions cs
  join public.employees e on e.id = cs.opened_by_employee_id
  where cs.cash_register_id = p_cash_register_id
    and cs.status = 'open'
  order by cs.opened_at desc
  limit 1;

  -- 4️⃣ Si no hay sesión abierta, devolver JSON vacío con estado
  if not found then
    return jsonb_build_object(
      'status', 'SESSION_NOT_FOUND',
      'message', 'No open session found for this cash register',
      'cash_register_id', p_cash_register_id,
      'store_id', p_store_id
    );
  end if;

  -- 5️⃣ Retornar sesión abierta con detalles
  return jsonb_build_object(
    'status', 'SESSION_OPEN',
    'session_id', v_session.id,
    'cash_register_id', v_session.cash_register_id,
    'store_id', v_session.store_id,
    'opened_by_employee_id', v_session.opened_by_employee_id,
    'opened_by_name', v_session.opened_by_name,
    'opened_by_role', v_session.opened_by_role,
    'opened_at', v_session.opened_at,
    'opening_cash', v_session.opening_cash,
    'notes', v_session.notes
  );
end;
$$;


ALTER FUNCTION "public"."get_open_cash_session"("p_store_id" "uuid", "p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_or_create_stripe_customer"() RETURNS TABLE("business_id" "uuid", "user_id" "uuid", "user_email" "text", "provider_customer_id" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_owner boolean := false;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  set local row_security = off;

  -- 🧭 Verificar si el usuario es dueño del negocio
  select exists(select 1 from business where auth_user_id = v_uid)
  into v_owner;

  if not v_owner then
    return query
    with emp as (
      select e.business_id, u.id as user_id, u.email::text as user_email
      from employees e
      join auth.users u on u.id = v_uid
      where e.auth_user_id = v_uid
      limit 1
    ),
    sub as (
      select s.provider_customer_id, s.business_id
      from subscriptions s
      join emp on emp.business_id = s.business_id
      order by s.created_at desc
      limit 1
    )
    select emp.business_id, emp.user_id, emp.user_email, sub.provider_customer_id
    from emp
    left join sub on emp.business_id = sub.business_id;
  else
    return query
    with biz as (
      select b.id as business_id, b.auth_user_id as user_id, u.email::text as user_email
      from business b
      join auth.users u on u.id = b.auth_user_id
      where b.auth_user_id = v_uid
      limit 1
    ),
    sub as (
      select s.provider_customer_id, s.business_id
      from subscriptions s
      join biz on biz.business_id = s.business_id
      order by s.created_at desc
      limit 1
    )
    select biz.business_id, biz.user_id, biz.user_email, sub.provider_customer_id
    from biz
    left join sub on biz.business_id = sub.business_id;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_or_create_stripe_customer"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_or_create_stripe_customer"("p_business_id" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_customer_id text;
  v_email text;
  v_business_name text;
  v_subscription_id uuid;
begin
  -- 1️⃣ Buscar si ya hay un customer asociado en subscriptions
  select provider_customer_id, id
  into v_customer_id, v_subscription_id
  from subscriptions
  where business_id = p_business_id
  order by created_at desc
  limit 1;

  if v_customer_id is not null then
    return v_customer_id;
  end if;

  -- 2️⃣ Obtener información del negocio (para crear el cliente en Stripe)
  select b.name, u.email
  into v_business_name, v_email
  from business b
  join auth.users u on u.id = b.auth_user_id
  where b.id = p_business_id;

  -- 3️⃣ Llamar a la función Edge Function o REST API que crea el cliente en Stripe
  -- ⚠️ Aquí Supabase no puede hacer la llamada directamente a Stripe (sin extensión HTTP)
  -- Por eso deberás llamar a este RPC desde tu backend (Next.js),
  -- y tu backend creará el cliente con Stripe y luego hará el siguiente UPDATE ↓

  raise notice '❗Debe crear el cliente en Stripe desde el backend (Next.js) y luego actualizar subscriptions.provider_customer_id.';

  return null;
end;
$$;


ALTER FUNCTION "public"."get_or_create_stripe_customer"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text") RETURNS TABLE("id" "uuid", "name" "text", "monthly_price" numeric, "yearly_price" numeric, "stripe_product_id" "text", "stripe_price_id" "text", "stripe_yearly_price_id" "text")
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select
    id,
    name,
    monthly_price,
    yearly_price,
    stripe_product_id,
    stripe_price_id,
    stripe_yearly_price_id
  from plans
  where stripe_price_id = p_price_id
     or stripe_yearly_price_id = p_price_id
  limit 1;
$$;


ALTER FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text", "use_test_mode" boolean DEFAULT false) RETURNS TABLE("id" "uuid", "name" "text", "monthly_price" numeric, "yearly_price" numeric, "stripe_product_id" "text", "stripe_price_id" "text", "stripe_yearly_price_id" "text", "employee_photo" boolean, "product_image" boolean, "employee_cards" boolean, "watermark_free_receipts" boolean)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  if use_test_mode then
    return query
      select
        p.id,
        p.name,
        p.monthly_price,
        p.yearly_price,
        p.stripe_product_id_test as stripe_product_id,
        p.stripe_price_id_test as stripe_price_id,
        p.stripe_yearly_price_id_test as stripe_yearly_price_id,
        p.employee_photo,
        p.product_image,
        p.employee_cards,
        p.watermark_free_receipts
      from plans p
      where p.stripe_price_id_test = p_price_id
         or p.stripe_yearly_price_id_test = p_price_id
      limit 1;
  else
    return query
      select
        p.id,
        p.name,
        p.monthly_price,
        p.yearly_price,
        p.stripe_product_id_prod as stripe_product_id,
        p.stripe_price_id_prod as stripe_price_id,
        p.stripe_yearly_price_id_prod as stripe_yearly_price_id,
        p.employee_photo,
        p.product_image,
        p.employee_cards,
        p.watermark_free_receipts
      from plans p
      where p.stripe_price_id_prod = p_price_id
         or p.stripe_yearly_price_id_prod = p_price_id
      limit 1;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text", "use_test_mode" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_plan_usage"("p_employee_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app'
    AS $_$
declare
  v_emp public.employees;
  v_business_id uuid;

  -- usage
  v_stores int := 0;
  v_registers int := 0;
  v_employees int := 0;
  v_sales_month int := 0;

  v_products int := 0;
  v_categories int := 0;

  v_month_start timestamptz;
  v_month_end timestamptz;

  -- subscription/tier
  v_sub public.account_subscriptions;
  v_tier public.billing_tiers;
  v_status text;

  v_limits jsonb := '{}'::jsonb;

  -- table existence
  v_has_products boolean := false;
  v_has_categories boolean := false;

  -- product/category columns
  v_products_has_business_id boolean := false;
  v_products_has_store_id boolean := false;

  v_categories_has_business_id boolean := false;
  v_categories_has_store_id boolean := false;
begin
  if auth.uid() is null then
    raise exception 'ERROR_AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  v_emp := app.get_authed_employee(p_employee_id);
  v_business_id := v_emp.business_id;

  -- Stores
  select count(*) into v_stores
  from public.stores s
  where s.business_id = v_business_id
    and s.is_active = true;

  -- Registers
  select count(*) into v_registers
  from public.cash_registers cr
  join public.stores s on s.id = cr.store_id
  where s.business_id = v_business_id
    and s.is_active = true
    and cr.is_active = true;

  -- Employees
  select count(*) into v_employees
  from public.employees e
  where e.business_id = v_business_id
    and e.is_active = true
    and e.is_fired = false;

  -- Sales this month (exclude draft)
  v_month_start := date_trunc('month', now());
  v_month_end := (date_trunc('month', now()) + interval '1 month');

  select count(*) into v_sales_month
  from public.sales sa
  where sa.business_id = v_business_id
    and sa.created_at >= v_month_start
    and sa.created_at < v_month_end
    and sa.status::text <> 'draft';

  -- Detect optional tables
  v_has_products := (to_regclass('public.products') is not null);
  v_has_categories := (to_regclass('public.categories') is not null);

  if v_has_products then
    select exists (
      select 1 from information_schema.columns
      where table_schema='public' and table_name='products' and column_name='business_id'
    ) into v_products_has_business_id;

    select exists (
      select 1 from information_schema.columns
      where table_schema='public' and table_name='products' and column_name='store_id'
    ) into v_products_has_store_id;

    if v_products_has_business_id then
      execute 'select count(*)::int from public.products p where p.business_id = $1'
        into v_products
        using v_business_id;
    elsif v_products_has_store_id then
      execute '
        select count(*)::int
        from public.products p
        join public.stores s on s.id = p.store_id
        where s.business_id = $1 and s.is_active = true
      '
        into v_products
        using v_business_id;
    else
      v_products := null;
    end if;
  else
    v_products := null;
  end if;

  if v_has_categories then
    select exists (
      select 1 from information_schema.columns
      where table_schema='public' and table_name='categories' and column_name='business_id'
    ) into v_categories_has_business_id;

    select exists (
      select 1 from information_schema.columns
      where table_schema='public' and table_name='categories' and column_name='store_id'
    ) into v_categories_has_store_id;

    if v_categories_has_business_id then
      execute 'select count(*)::int from public.categories c where c.business_id = $1'
        into v_categories
        using v_business_id;
    elsif v_categories_has_store_id then
      execute '
        select count(*)::int
        from public.categories c
        join public.stores s on s.id = c.store_id
        where s.business_id = $1 and s.is_active = true
      '
        into v_categories
        using v_business_id;
    else
      v_categories := null;
    end if;
  else
    v_categories := null;
  end if;

  -- Resolve subscription (owner = auth.uid())
  select s.* into v_sub
  from public.account_subscriptions s
  where s.account_id = auth.uid()
  limit 1;

  if v_sub.id is null then
    v_status := 'starter';

    select t.* into v_tier
    from public.billing_tiers t
    where t.code = 'starter'
      and t.is_active = true
    limit 1;

    if v_tier.id is null then
      raise exception 'ERROR_TIER_STARTER_NOT_FOUND';
    end if;
  else
    v_status := v_sub.status;

    select t.* into v_tier
    from public.billing_tiers t
    where t.id = v_sub.billing_tier_id
    limit 1;

    if v_tier.id is null then
      raise exception 'ERROR_TIER_NOT_FOUND';
    end if;
  end if;

  v_limits := coalesce(v_tier.entitlements -> 'limits', '{}'::jsonb);

  return jsonb_build_object(
    'business_id', v_business_id,
    'month_start', v_month_start,
    'month_end', v_month_end,

    'tier', jsonb_build_object(
      'id', v_tier.id,
      'code', v_tier.code,
      'status', v_status
    ),

    'usage', jsonb_build_object(
      'stores', v_stores,
      'registers', v_registers,
      'employees', v_employees,
      'categories', v_categories,
      'products', v_products,
      'sales_per_month', v_sales_month
    ),

    'limits', v_limits,

    'overages', jsonb_build_object(
      'stores', case when (v_limits ? 'stores') and (v_limits->>'stores') is not null
                 then v_stores > (v_limits->>'stores')::int else false end,
      'registers', case when (v_limits ? 'registers') and (v_limits->>'registers') is not null
                    then v_registers > (v_limits->>'registers')::int else false end,
      'employees', case when (v_limits ? 'employees') and (v_limits->>'employees') is not null
                    then v_employees > (v_limits->>'employees')::int else false end,
      'categories', case when (v_limits ? 'categories') and (v_limits->>'categories') is not null and v_categories is not null
                     then v_categories > (v_limits->>'categories')::int else false end,
      'products', case when (v_limits ? 'products') and (v_limits->>'products') is not null and v_products is not null
                   then v_products > (v_limits->>'products')::int else false end,
      'sales_per_month', case when (v_limits ? 'sales_per_month') and (v_limits->>'sales_per_month') is not null
                         then v_sales_month > (v_limits->>'sales_per_month')::int else false end
    )
  );
end;
$_$;


ALTER FUNCTION "public"."get_plan_usage"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_pos_context"("p_store_id" "uuid", "p_cash_register_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_employee employees;
  v_store stores;
  v_cash_register cash_registers;
  v_session_id uuid;
  v_session_status text;
  v_store_count integer;
  v_cash_register_count integer;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  /* EMPLOYEE */
  select *
  into v_employee
  from employees
  where auth_user_id = v_uid
    and store_id = p_store_id
  limit 1;

  if not found then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_employee.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  /* STORE */
  select *
  into v_store
  from stores
  where id = p_store_id
    and is_active = true
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  /* CASH REGISTER */
  select *
  into v_cash_register
  from cash_registers
  where id = p_cash_register_id
    and store_id = p_store_id
    and is_active = true
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  /* CASH SESSION */
  select
    cs.id,
    'SESSION_OPEN'::text
  into v_session_id, v_session_status
  from cash_sessions cs
  where cs.cash_register_id = p_cash_register_id
    and cs.status = 'open'
  order by cs.opened_at desc
  limit 1;

  if not found then
    v_session_id := null;
    v_session_status := 'SESSION_NOT_FOUND';
  end if;

  /* STORE COUNT (user context) */
  select count(distinct e.store_id)
  into v_store_count
  from employees e
  join stores s on s.id = e.store_id
  where e.auth_user_id = v_uid
    and e.is_active = true
    and s.is_active = true;

  /* CASH REGISTERS COUNT (current store) */
  select count(*)
  into v_cash_register_count
  from cash_registers
  where store_id = p_store_id
    and is_active = true;

  /* RESPONSE */
  return json_build_object(
    'employee', json_build_object(
      'is_active', v_employee.is_active,
      'full_name', v_employee.full_name,
      'role', v_employee.role,
      'requieres_pin_cash_register', v_employee.requieres_pin_cash_register
    ),
    'session', json_build_object(
      'session_id', v_session_id,
      'status', v_session_status
    ),
    'store', json_build_object(
      'id', v_store.id,
      'name', v_store.name,
      'logo_url', v_store.logo_url,  -- aquí agregamos logo_url
      'country', v_store.country,
      'currency_code', v_store.currency_code,
      'current_user_role', v_employee.role,
      'stores_count', v_store_count,
      'cash_registers_count', v_cash_register_count
    ),
    'cash_register', json_build_object(
      'id', v_cash_register.id,
      'name', v_cash_register.name
    )
  );
end;
$$;


ALTER FUNCTION "public"."get_pos_context"("p_store_id" "uuid", "p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_recent_sales"("p_store_id" "uuid") RETURNS TABLE("sale_id" "uuid", "employee_id" "uuid", "employee_name" "text", "total" numeric, "payment_method" "public"."payment_method", "paid_at" timestamp with time zone, "status" "public"."sale_status")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
begin
  set local row_security = off;

  -- 🔎 Obtener empleado actual y validar acceso
  v_self := app.current_employee_in_store(p_store_id);

  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_DEACTIVATED';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 📅 Limitar al día actual
  if v_self.role = 'owner' then
    return query
      select
        s.id as sale_id,
        s.employee_id,
        e.full_name as employee_name,
        s.grand_total as total,
        s.payment_method,
        s.paid_at,
        s.status
      from sales s
      left join employees e on e.id = s.employee_id
      where s.store_id = p_store_id
        and s.paid_at::date = current_date
      order by s.paid_at desc
      limit 20;

  else
    return query
      select
        s.id as sale_id,
        s.employee_id,
        e.full_name as employee_name,
        s.grand_total as total,
        s.payment_method,
        s.paid_at,
        s.status
      from sales s
      left join employees e on e.id = s.employee_id
      where s.store_id = p_store_id
        and s.employee_id = v_self.id
        and s.paid_at::date = current_date
      order by s.paid_at desc
      limit 20;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_recent_sales"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_sale_by_id"("p_sale_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_sale sales;
  v_store_id uuid;
  v_emp employees;
  v_register cash_registers;
  v_items jsonb;
begin
  set local row_security = off;

  -- 🔍 Buscar la venta
  select * into v_sale
  from sales
  where id = p_sale_id
  limit 1;

  if not found then
    raise exception 'SALE_NOT_FOUND';
  end if;

  v_store_id := v_sale.store_id;

  -- 👤 Obtener y validar el empleado actual
  v_emp := app.current_employee_in_store(v_store_id);

  -- ===============================
  -- 🔒 Validaciones de acceso
  -- ===============================
  if v_emp.role = 'owner' then
    -- 🔹 Si es owner, validar que la venta pertenezca al mismo negocio
    if v_emp.business_id <> v_sale.business_id then
      raise exception 'ACCESS_DENIED_CROSS_BUSINESS';
    end if;
  else
    -- 🔹 Si es admin o cajero, validar que la venta pertenezca al mismo store
    if v_emp.store_id <> v_sale.store_id then
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;
  end if;

  -- 💵 Obtener información de la caja
  select * into v_register
  from cash_registers
  where id = v_sale.cash_register_id
  limit 1;

  -- 📦 Obtener ítems de la venta
  select json_agg(
    json_build_object(
      'id', si.id,
      'product_id', si.product_id,
      'name', si.name,
      'quantity', si.quantity,
      'unit_price', si.unit_price,
      'discount_amount', si.discount_amount,
      'tax_amount', si.tax_amount
    )
  )
  into v_items
  from sale_items si
  where si.sale_id = v_sale.id;

  -- 🧾 Retornar la venta completa
  return json_build_object(
    'id', v_sale.id,
    'store_id', v_sale.store_id,
    'business_id', v_sale.business_id,
    'employee', json_build_object(
      'id', v_emp.id,
      'full_name', v_emp.full_name,
      'role', v_emp.role
    ),
    'cash_register', json_build_object(
      'id', v_register.id,
      'name', v_register.name
    ),
    'status', v_sale.status,
    'is_refund', v_sale.is_refund,
    'subtotal', v_sale.subtotal,
    'discount_total', v_sale.discount_total,
    'tax_total', v_sale.tax_total,
    'grand_total', v_sale.grand_total,
    'currency_code', v_sale.currency_code,
    'payment_method', v_sale.payment_method,
    'payment_amount', v_sale.payment_amount,
    'paid_at', v_sale.paid_at,
    'notes', v_sale.notes,
    'created_at', v_sale.created_at,
    'items', coalesce(v_items, '[]'::jsonb)
  );
end;
$$;


ALTER FUNCTION "public"."get_sale_by_id"("p_sale_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_sales_by_register"("p_cash_register_id" "uuid", "p_cash_session_id" "uuid" DEFAULT NULL::"uuid", "p_invoice_id" bigint DEFAULT NULL::bigint, "p_limit" integer DEFAULT 20, "p_offset" integer DEFAULT 0) RETURNS TABLE("id" "uuid", "invoice_id" bigint, "sale_date" timestamp with time zone, "grand_total" numeric, "money_received" numeric, "change_amount" numeric, "payment_method" "public"."payment_method", "status" "public"."sale_status", "is_refund" boolean, "is_offline" boolean, "employee_id" "uuid", "employee_name" "text", "cash_register_id" "uuid", "cash_register_name" "text", "cash_session_id" "uuid", "items" "jsonb", "total_count" bigint)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  return query
  with filtered as (
    select s.*
    from sales s
    where s.cash_register_id = p_cash_register_id
      and (
        p_cash_session_id is null
        or s.cash_session_id = p_cash_session_id
      )
      and (
        p_invoice_id is null
        or s.invoice_id = p_invoice_id
      )
  ),
  enriched as (
    select
      f.*,
      e.full_name as employee_name,
      cr.name as cash_register_name,
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', si.id,
            'product_id', si.product_id,
            'employee_id', si.employee_id,
            'name', si.name,
            'quantity', si.quantity,
            'unit_price', si.unit_price,
            'discount', si.discount_amount,
            'tax', si.tax_amount,
            'total',
              (si.quantity * si.unit_price)
              - si.discount_amount
              + si.tax_amount
          )
        )
        from sale_items si
        where si.sale_id = f.id
      ) as items
    from filtered f
    left join employees e on e.id = f.employee_id
    left join cash_registers cr on cr.id = f.cash_register_id
  )
  select
    en.id,
    en.invoice_id,
    en.sale_date,
    en.grand_total,
    en.money_received,
    en.change_amount,
    en.payment_method,
    en.status,
    en.is_refund,
    en.is_offline,
    en.employee_id,
    en.employee_name,
    en.cash_register_id,
    en.cash_register_name,
    en.cash_session_id,
    coalesce(en.items, '[]'::jsonb),
    count(*) over() as total_count
  from enriched en
  order by en.sale_date desc
  limit p_limit
  offset p_offset;
end;
$$;


ALTER FUNCTION "public"."get_sales_by_register"("p_cash_register_id" "uuid", "p_cash_session_id" "uuid", "p_invoice_id" bigint, "p_limit" integer, "p_offset" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_end_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_status" "public"."sale_status" DEFAULT NULL::"public"."sale_status", "p_employee_id" "uuid" DEFAULT NULL::"uuid") RETURNS TABLE("sale_id" "uuid", "created_at" timestamp with time zone, "employee_name" "text", "payment_method" "public"."payment_method", "subtotal" numeric, "discount" numeric, "tax" numeric, "total" numeric, "status" "public"."sale_status")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
begin
  return query
  select 
    s.id as sale_id,
    s.created_at,
    e.full_name as employee_name,
    s.payment_method,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.status
  from sales s
  join employees e on e.id = s.employee_id
  where s.store_id = p_store_id
    and (p_start_date is null or s.created_at >= p_start_date)
    and (p_end_date is null or s.created_at <= p_end_date)
    and (p_status is null or s.status = p_status)
    and (p_employee_id is null or s.employee_id = p_employee_id)
  order by s.created_at desc;
end;
$$;


ALTER FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_end_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_status" "public"."sale_status" DEFAULT NULL::"public"."sale_status", "p_employee_id" "uuid" DEFAULT NULL::"uuid", "p_limit" integer DEFAULT 20, "p_offset" integer DEFAULT 0, "p_sale_id" "uuid" DEFAULT NULL::"uuid") RETURNS TABLE("id" "uuid", "sale_id" "uuid", "store_id" "uuid", "cash_register_id" "uuid", "cash_register_name" "text", "created_at" timestamp with time zone, "employee_name" "text", "payment_method" "public"."payment_method", "subtotal" numeric, "discount" numeric, "tax" numeric, "total" numeric, "status" "public"."sale_status", "total_count" bigint)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  -- 🔐 Obtener contexto del empleado
  v_emp := app.current_employee_in_store(p_store_id);

  -- ❌ Validaciones de acceso
  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  -- 📄 Retornar historial
  return query
  select 
    s.id as id,          -- 🆕 Mismo valor que sale_id
    s.id as sale_id,
    s.store_id,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.created_at,
    e.full_name as employee_name,
    s.payment_method,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.status,
    count(*) over() as total_count
  from sales s
  join employees e on e.id = s.employee_id
  left join cash_registers cr on cr.id = s.cash_register_id
  where s.store_id = p_store_id
    and (p_sale_id is null or s.id = p_sale_id)
    and (p_sale_id is not null or (
      (p_status is null or s.status = p_status)
      and (p_employee_id is null or s.employee_id = p_employee_id)
    ))
  order by s.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;


ALTER FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid", "p_limit" integer, "p_offset" integer, "p_sale_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_sales_trend"("p_store_id" "uuid", "p_range" "text" DEFAULT '30d'::"text") RETURNS TABLE("period" "text", "total_sales" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_start timestamptz;
  v_end timestamptz := now();
  v_group_by text;
begin
  set local row_security = off;

  -- 🕒 Determine range and grouping granularity
  if p_range = '3m' then
    v_start := date_trunc('day', now() - interval '3 months');
    v_group_by := 'day';
  elsif p_range = '30d' then
    v_start := date_trunc('day', now() - interval '30 days');
    v_group_by := 'day';
  elsif p_range = '7d' then
    v_start := date_trunc('day', now() - interval '7 days');
    v_group_by := 'day';
  elsif p_range = '1d' then
    v_start := date_trunc('hour', now() - interval '24 hours');
    v_group_by := 'hour';
  elsif p_range = '1h' then
    v_start := date_trunc('minute', now() - interval '60 minutes');
    v_group_by := 'minute';
  else
    v_start := date_trunc('day', now() - interval '30 days');
    v_group_by := 'day';
  end if;

  -- 📊 Aggregate total sales by the chosen granularity
  if v_group_by = 'day' then
    return query
    select
      to_char(date_trunc('day', s.created_at), 'YYYY-MM-DD') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from sales s
    where s.store_id = p_store_id
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;

  elsif v_group_by = 'hour' then
    return query
    select
      to_char(date_trunc('hour', s.created_at), 'YYYY-MM-DD HH24:00') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from sales s
    where s.store_id = p_store_id
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;

  elsif v_group_by = 'minute' then
    return query
    select
      to_char(date_trunc('minute', s.created_at), 'HH24:MI') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from sales s
    where s.store_id = p_store_id
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;
  end if;

end;
$$;


ALTER FUNCTION "public"."get_sales_trend"("p_store_id" "uuid", "p_range" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_stock"("p_store" "uuid", "p_product" "uuid") RETURNS numeric
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_stock numeric;
begin
  -- 🔒 Validar empleado
  v_self := app.current_employee_in_store(p_store);
  if v_self.id is null then
    raise exception 'ACCESS_DENIED: employee not found in store';
  end if;

  -- 🧮 Consultar stock actual
  select on_hand into v_stock
  from stock_items
  where store_id = p_store
    and product_id = p_product;

  return coalesce(v_stock, 0);
end;
$$;


ALTER FUNCTION "public"."get_stock"("p_store" "uuid", "p_product" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text" DEFAULT NULL::"text", "p_from_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_to_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_product_id" "uuid" DEFAULT NULL::"uuid", "p_min_qty" numeric DEFAULT NULL::numeric, "p_max_qty" numeric DEFAULT NULL::numeric) RETURNS TABLE("id" "uuid", "store_id" "uuid", "product_id" "uuid", "date" timestamp with time zone, "type" "public"."movement_type", "quantity" numeric, "unit_cost" numeric, "reason" "text", "ref_table" "text", "ref_id" "uuid", "created_by" "uuid", "created_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
begin
  set local row_security = off;

  -- 👤 Validar empleado actual
  v_self := app.current_employee_in_store(p_store_id);

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED: Only owner or admin can view stock movements';
  end if;

  if not v_self.is_active then
    raise exception 'Employee is inactive';
  end if;

  return query
  select
    sm.id,
    sm.store_id,
    sm.product_id,
    sm.date,
    sm.type,
    sm.quantity,
    sm.unit_cost,
    sm.reason,
    sm.ref_table,
    sm.ref_id,
    sm.created_by,
    sm.created_at
  from stock_movements sm
  where sm.store_id = p_store_id
    and (p_type is null or sm.type = p_type::movement_type)
    and (p_from_date is null or sm.date >= p_from_date)
    and (p_to_date is null or sm.date <= p_to_date)
    and (p_product_id is null or sm.product_id = p_product_id)
    and (p_min_qty is null or sm.quantity >= p_min_qty)
    and (p_max_qty is null or sm.quantity <= p_max_qty)
  order by sm.date desc;
end;
$$;


ALTER FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text" DEFAULT NULL::"text", "p_from_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_to_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_product_id" "uuid" DEFAULT NULL::"uuid", "p_min_qty" numeric DEFAULT NULL::numeric, "p_max_qty" numeric DEFAULT NULL::numeric, "p_limit" integer DEFAULT 10, "p_offset" integer DEFAULT 0) RETURNS TABLE("id" "uuid", "store_id" "uuid", "product_id" "uuid", "date" timestamp with time zone, "type" "public"."movement_type", "quantity" numeric, "unit_cost" numeric, "reason" "text", "ref_table" "text", "ref_id" "uuid", "created_by" "uuid", "created_at" timestamp with time zone, "total_count" bigint)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_from timestamptz;
  v_to timestamptz;
begin
  set local row_security = off;

  -- 👤 Validar empleado actual
  v_self := app.current_employee_in_store(p_store_id);

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🗓️ Lógica de fechas por defecto (Últimos 360 días)
  v_to := coalesce(p_to_date, now());
  v_from := coalesce(p_from_date, v_to - interval '360 days');

  -- 🔢 Consulta paginada + conteo total
  return query
  with filtered as (
    select
      sm.id,
      sm.store_id,
      sm.product_id,
      sm.date,
      sm.type,
      sm.quantity,
      sm.unit_cost,
      sm.reason,
      sm.ref_table,
      sm.ref_id,
      sm.created_by,
      sm.created_at
    from stock_movements sm
    where sm.store_id = p_store_id
      and (p_type is null or sm.type = p_type::movement_type)
      and (sm.date >= v_from) -- Usamos las variables calculadas
      and (sm.date <= v_to)   -- Usamos las variables calculadas
      and (p_product_id is null or sm.product_id = p_product_id)
      and (p_min_qty is null or sm.quantity >= p_min_qty)
      and (p_max_qty is null or sm.quantity <= p_max_qty)
  ),
  counted as (
    select count(*) as total from filtered
  )
  select
    f.id,
    f.store_id,
    f.product_id,
    f.date,
    f.type,
    f.quantity,
    f.unit_cost,
    f.reason,
    f.ref_table,
    f.ref_id,
    f.created_by,
    f.created_at,
    c.total as total_count
  from filtered f, counted c
  order by f.date desc
  limit p_limit
  offset p_offset;
end;
$$;


ALTER FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric, "p_limit" integer, "p_offset" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_store_by_id"("p_store_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_is_owner boolean := false;
  v_result json;
begin
  set local row_security = off;

  -- 🧩 Obtener la tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👤 Usuario actual
  v_self := app.current_employee_in_store(p_store_id);

  -- 👑 Es dueño?
  select exists (
    select 1
    from business b
    where b.id = v_store.business_id
      and b.auth_user_id = v_self.auth_user_id
  ) into v_is_owner;

  -- 🚫 Tienda inactiva
  if not v_store.is_active then
    if v_is_owner then
      raise exception 'STORE_INACTIVE_OWNER';
    else
      raise exception 'STORE_INACTIVE_EMPLOYEE';
    end if;
  end if;

  -- ✅ Retorno según rol
  if v_self.role in ('owner','admin') then
    select json_build_object(
      'id', s.id,
      'name', s.name,
      'logo_url', s.logo_url,
      'country', s.country,              -- 👈 CLAVE
      'currency_code', s.currency_code,  -- opcional (legacy)
      'address', s.address,
      'phone', s.phone,
      'is_active', s.is_active,
      'created_at', s.created_at,
      'current_user_role', v_self.role
    )
    into v_result
    from stores s
    where s.id = p_store_id;

  elsif v_self.role = 'cashier' then
    select json_build_object(
      'id', s.id,
      'name', s.name,
      'logo_url', s.logo_url,
      'country', s.country,              -- 👈 CLAVE
      'currency_code', s.currency_code,
      'address', s.address,
      'phone', s.phone,
      'is_active', s.is_active,
      'created_at', null,
      'current_user_role', v_self.role
    )
    into v_result
    from stores s
    where s.id = p_store_id;

  else
    raise exception 'ROLE_INVALID';
  end if;

  return v_result;
end;
$$;


ALTER FUNCTION "public"."get_store_by_id"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_store_cash_registers"("p_store_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_result json;
begin
  set local row_security = off;

  -- 🔍 Obtener empleado actual en la tienda
  v_self := app.current_employee_in_store(p_store_id);

  -- 🔍 Obtener la tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 🔹 Owner / Admin → ven todos los detalles de las cajas
  if v_self.role in ('owner', 'admin') then
    if v_self.role = 'admin' and not v_self.is_active then
      raise exception 'ADMIN_INACTIVE';
    end if;

    select json_agg(
      json_build_object(
        'id', c.id,
        'store_id', c.store_id,
        'name', c.name,
        'is_active', c.is_active,
        'created_at', c.created_at,
        'updated_at', c.updated_at
      )
      order by c.created_at desc
    )
    into v_result
    from cash_registers c
    where c.store_id = p_store_id;

  -- 🔹 Cajero → solo ve cajas activas y puede ver su estado
  elsif v_self.role = 'cashier' then
    select json_agg(
      json_build_object(
        'id', c.id,
        'store_id', c.store_id,
        'name', c.name,
        'is_active', c.is_active,
        'created_at', null,
        'updated_at', null
      )
      order by c.created_at desc
    )
    into v_result
    from cash_registers c
    where c.store_id = p_store_id
      and c.is_active = true; -- ✅ solo cajas activas

  else
    raise exception 'ACCESS_DENIED';
  end if;

  -- ✅ Devuelve el array JSON de cajas
  return v_result;
end;
$$;


ALTER FUNCTION "public"."get_store_cash_registers"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_store_cash_registers_context"("p_store_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_cash_registers json;
  v_stores_count integer;
begin
  set local row_security = off;

  /* -------------------------------------------------
     EMPLOYEE CONTEXT
  ------------------------------------------------- */
  v_self := app.current_employee_in_store(p_store_id);

  /* -------------------------------------------------
     STORE
  ------------------------------------------------- */
  select *
  into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  /* -------------------------------------------------
     CASH REGISTERS (solo lo necesario)
  ------------------------------------------------- */
  if v_self.role in ('owner','admin') then
    select json_agg(
      json_build_object(
        'id', c.id,
        'store_id', c.store_id,
        'name', c.name,
        'is_active', c.is_active
      )
      order by c.created_at desc
    )
    into v_cash_registers
    from cash_registers c
    where c.store_id = p_store_id;

  elsif v_self.role = 'cashier' then
    select json_agg(
      json_build_object(
        'id', c.id,
        'store_id', c.store_id,
        'name', c.name,
        'is_active', c.is_active
      )
      order by c.created_at desc
    )
    into v_cash_registers
    from cash_registers c
    where c.store_id = p_store_id
      and c.is_active = true;

  else
    raise exception 'ACCESS_DENIED';
  end if;

  /* -------------------------------------------------
     USER STORES COUNT (reemplaza get_user_stores)
  ------------------------------------------------- */
  select count(*)
  into v_stores_count
  from stores s
  join business b on b.id = s.business_id
  where b.auth_user_id = v_self.auth_user_id;

  /* -------------------------------------------------
     RESPONSE
  ------------------------------------------------- */
  return json_build_object(
    'store', json_build_object(
      'id', v_store.id,
      'name', v_store.name,
      'current_user_role', v_self.role
    ),
    'cash_registers', coalesce(v_cash_registers, '[]'::json),
    'stores_count', v_stores_count
  );
end;
$$;


ALTER FUNCTION "public"."get_store_cash_registers_context"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_store_employees"("p_store_id" "uuid") RETURNS TABLE("id" "uuid", "internal_id" "text", "full_name" "text", "email" "text", "role" "public"."employee_role", "phone_number" "text", "photo" "text", "is_active" boolean, "is_fired" boolean, "invitation_status" "public"."invitation_status", "pin_hash" "text", "requieres_pin_cash_register" boolean, "created_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
begin
  set local row_security = off;

  -- 🧩 Obtener contexto del empleado actual (quien consulta)
  v_self := app.current_employee_in_store(p_store_id);

  select * into v_store
  from stores
  where stores.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👑 OWNER & ADMIN → Pueden ver la mayoría de los datos para gestión
  if v_self.role in ('owner', 'admin') then
    return query
      select
        e.id,
        e.internal_id,
        e.full_name,
        e.email,
        e.role,
        e.phone_number,
        e.photo_url as photo,
        e.is_active,
        e.is_fired,
        e.invitation_status,
        e.pin_hash, -- Necesario para que el Admin/Owner gestione o vea si hay PIN asignado
        e.requieres_pin_cash_register,
        e.created_at
      from employees e
      where e.store_id = p_store_id
        and (v_self.role = 'owner' or e.is_active = true) -- Admin solo ve activos
      order by e.created_at;

  -- 💵 CASHIER → Solo ve lo necesario para que el POS valide el PIN offline
  elsif v_self.role = 'cashier' then
    return query
      select
        e.id,
        e.internal_id, -- Crítico para identificar quién mete el PIN
        e.full_name,
        null::text as email,
        e.role,
        null::text as phone_number,
        e.photo_url as photo,
        e.is_active,
        false as is_fired, -- No necesita ver quién está despedido
        e.invitation_status,
        e.pin_hash, -- REQUERIDO: Para que el frontend compare el PIN ingresado offline
        e.requieres_pin_cash_register,
        null::timestamptz as created_at
      from employees e
      where e.store_id = p_store_id
        and e.is_active = true
        and e.is_fired = false
      order by e.created_at;

  else
    raise exception 'ROLE_INVALID';
  end if;
end;
$$;


ALTER FUNCTION "public"."get_store_employees"("p_store_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_store_products"("p_store_id" "uuid", "p_search" "text" DEFAULT NULL::"text", "p_product_id" "text" DEFAULT NULL::"text", "p_sku" "text" DEFAULT NULL::"text", "p_status" "public"."product_status" DEFAULT NULL::"public"."product_status", "p_limit" integer DEFAULT 20, "p_offset" integer DEFAULT 0) RETURNS TABLE("id" "uuid", "store_id" "uuid", "name" "text", "sku" "text", "barcode" "text", "image_url" "text", "price" numeric, "secondary_price" numeric, "tertiary_price" numeric, "cost_price" numeric, "tax" numeric, "status" "public"."product_status", "category_id" "uuid", "category_name" "text", "on_hand" numeric, "has_expiration" boolean, "created_at" timestamp with time zone, "updated_at" timestamp with time zone, "total_count" bigint)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
begin
  set local row_security = off;

  -- 🏬 Validar tienda
  select * into v_store
  from stores
  where stores.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 👤 Validar empleado actual
  v_self := app.current_employee_in_store(p_store_id);

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  if v_self.role = 'admin' and not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- ✅ Consulta principal
  return query
  select
    p.id,
    p.store_id,
    p.name,
    p.sku,
    p.barcode,
    p.image_url,   -- ✅ NUEVO

    p.price,
    p.secondary_price,   -- ✅ NUEVO
    p.tertiary_price,    -- ✅ NUEVO

    p.cost_price,
    p.tax,
    p.status,
    p.category_id,
    c.name as category_name,
    coalesce(si.on_hand, 0) as on_hand,
    p.has_expiration,
    p.created_at,
    p.updated_at,
    count(p.id) over() as total_count
  from products p
  left join categories c on c.id = p.category_id
  left join stock_items si
    on si.product_id = p.id
   and si.store_id = p_store_id
  where p.store_id = p_store_id
    and (p_product_id is null or p.id::text = trim(p_product_id))
    and (p_sku is null or p.sku ilike '%' || trim(p_sku) || '%')
    and (
      p_search is null or (
        p.name ilike '%' || trim(p_search) || '%'
        or p.sku ilike '%' || trim(p_search) || '%'
        or p.barcode ilike '%' || trim(p_search) || '%'
      )
    )
    and (p_status is null or p.status = p_status)
  order by p.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;


ALTER FUNCTION "public"."get_store_products"("p_store_id" "uuid", "p_search" "text", "p_product_id" "text", "p_sku" "text", "p_status" "public"."product_status", "p_limit" integer, "p_offset" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_subscription"("use_test_mode" boolean DEFAULT false) RETURNS TABLE("id" "uuid", "business_id" "uuid", "plan_id" "uuid", "plan_name" "text", "stripe_product_id" "text", "stripe_price_id" "text", "provider" "text", "provider_customer_id" "text", "provider_subscription_id" "text", "provider_subscription_item_id" "text", "provider_price_id" "text", "status" "text", "trial_start" timestamp with time zone, "trial_end" timestamp with time zone, "current_period_start" timestamp with time zone, "current_period_end" timestamp with time zone, "canceled_at" timestamp with time zone, "created_at" timestamp with time zone, "updated_at" timestamp with time zone, "last_plan_id" "uuid", "last_plan_name" "text", "last_status" "text", "last_canceled_at" timestamp with time zone, "last_change_type" "text", "last_changed_at" timestamp with time zone, "monthly_changes" integer, "last_change_month" integer, "last_change_year" integer)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  if use_test_mode then
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_test as stripe_product_id,
      p.stripe_price_id_test as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at,
      s.last_plan_id,
      lp.name as last_plan_name,
      s.last_status,
      s.last_canceled_at,
      sh.change_type as last_change_type,
      sh.changed_at as last_changed_at,
      s.monthly_changes,
      s.last_change_month,
      s.last_change_year
    from subscriptions s
    left join plans p on p.id = s.plan_id
    left join plans lp on lp.id = s.last_plan_id
    left join subscription_history sh on sh.business_id = s.business_id
    join business b on b.id = s.business_id
    where b.auth_user_id = auth.uid()
    order by sh.changed_at desc nulls last, s.updated_at desc
    limit 1;
  else
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_prod as stripe_product_id,
      p.stripe_price_id_prod as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at,
      s.last_plan_id,
      lp.name as last_plan_name,
      s.last_status,
      s.last_canceled_at,
      sh.change_type as last_change_type,
      sh.changed_at as last_changed_at,
      s.monthly_changes,
      s.last_change_month,
      s.last_change_year
    from subscriptions s
    left join plans p on p.id = s.plan_id
    left join plans lp on lp.id = s.last_plan_id
    left join subscription_history sh on sh.business_id = s.business_id
    join business b on b.id = s.business_id
    where b.auth_user_id = auth.uid()
    order by sh.changed_at desc nulls last, s.updated_at desc
    limit 1;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_subscription"("use_test_mode" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_subscription_by_customer"("p_provider_customer_id" "text", "use_test_mode" boolean DEFAULT false) RETURNS TABLE("id" "uuid", "business_id" "uuid", "plan_id" "uuid", "plan_name" "text", "stripe_product_id" "text", "stripe_price_id" "text", "provider" "text", "provider_customer_id" "text", "provider_subscription_id" "text", "provider_subscription_item_id" "text", "provider_price_id" "text", "status" "text", "trial_start" timestamp with time zone, "trial_end" timestamp with time zone, "current_period_start" timestamp with time zone, "current_period_end" timestamp with time zone, "canceled_at" timestamp with time zone, "created_at" timestamp with time zone, "updated_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  if use_test_mode then
    -- 🔹 Modo TEST
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_test as stripe_product_id,  -- ✅ usa test
      p.stripe_price_id_test as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at
    from subscriptions s
    left join plans p on p.id = s.plan_id
    where s.provider_customer_id = p_provider_customer_id
    order by s.created_at desc
    limit 1;
  else
    -- 🔹 Modo PRODUCCIÓN
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_prod as stripe_product_id,  -- ✅ usa prod
      p.stripe_price_id_prod as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at
    from subscriptions s
    left join plans p on p.id = s.plan_id
    where s.provider_customer_id = p_provider_customer_id
    order by s.created_at desc
    limit 1;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_subscription_by_customer"("p_provider_customer_id" "text", "use_test_mode" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_subscription_by_store"("p_store_id" "uuid", "use_test_mode" boolean DEFAULT false) RETURNS TABLE("id" "uuid", "business_id" "uuid", "plan_id" "uuid", "plan_name" "text", "stripe_product_id" "text", "stripe_price_id" "text", "provider" "text", "provider_customer_id" "text", "provider_subscription_id" "text", "provider_subscription_item_id" "text", "provider_price_id" "text", "status" "text", "trial_start" timestamp with time zone, "trial_end" timestamp with time zone, "current_period_start" timestamp with time zone, "current_period_end" timestamp with time zone, "canceled_at" timestamp with time zone, "created_at" timestamp with time zone, "updated_at" timestamp with time zone, "last_plan_id" "uuid", "last_plan_name" "text", "last_status" "text", "last_canceled_at" timestamp with time zone, "last_change_type" "text", "last_changed_at" timestamp with time zone, "monthly_changes" integer, "last_change_month" integer, "last_change_year" integer)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_business_id uuid;
begin
  set local row_security = off;

  -- 🧩 1️⃣ Verificar parámetro válido
  if p_store_id is null then
    raise exception 'STORE_ID_REQUIRED: Debes proporcionar el ID de la tienda.';
  end if;

  -- 🧭 2️⃣ Obtener el business_id directamente desde la tienda
  select s.business_id
  into v_business_id
  from stores s
  where s.id = p_store_id
  limit 1;

  if v_business_id is null then
    raise exception 'STORE_NOT_FOUND: No se encontró la tienda especificada.';
  end if;

  -- 🧾 3️⃣ Consultar la suscripción del negocio (según modo)
  if use_test_mode then
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_test as stripe_product_id,
      p.stripe_price_id_test as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at,
      s.last_plan_id,
      lp.name as last_plan_name,
      s.last_status,
      s.last_canceled_at,
      sh.change_type as last_change_type,
      sh.changed_at as last_changed_at,
      s.monthly_changes,
      s.last_change_month,
      s.last_change_year
    from subscriptions s
    left join plans p on p.id = s.plan_id
    left join plans lp on lp.id = s.last_plan_id
    left join subscription_history sh on sh.business_id = s.business_id
    where s.business_id = v_business_id
    order by sh.changed_at desc nulls last, s.updated_at desc
    limit 1;
  else
    return query
    select
      s.id,
      s.business_id,
      s.plan_id,
      p.name as plan_name,
      p.stripe_product_id_prod as stripe_product_id,
      p.stripe_price_id_prod as stripe_price_id,
      s.provider,
      s.provider_customer_id,
      s.provider_subscription_id,
      s.provider_subscription_item_id,
      s.provider_price_id,
      s.status,
      s.trial_start,
      s.trial_end,
      s.current_period_start,
      s.current_period_end,
      s.canceled_at,
      s.created_at,
      s.updated_at,
      s.last_plan_id,
      lp.name as last_plan_name,
      s.last_status,
      s.last_canceled_at,
      sh.change_type as last_change_type,
      sh.changed_at as last_changed_at,
      s.monthly_changes,
      s.last_change_month,
      s.last_change_year
    from subscriptions s
    left join plans p on p.id = s.plan_id
    left join plans lp on lp.id = s.last_plan_id
    left join subscription_history sh on sh.business_id = s.business_id
    where s.business_id = v_business_id
    order by sh.changed_at desc nulls last, s.updated_at desc
    limit 1;
  end if;
end;
$$;


ALTER FUNCTION "public"."get_subscription_by_store"("p_store_id" "uuid", "use_test_mode" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_trial_status"() RETURNS TABLE("business_id" "uuid", "is_trialing" boolean, "trial_end" timestamp with time zone)
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  select
    s.business_id,
    s.status = 'trialing' as is_trialing,
    s.trial_end
  from subscriptions s
  join business b on b.id = s.business_id
  where b.auth_user_id = auth.uid()
  order by s.created_at desc
  limit 1;
$$;


ALTER FUNCTION "public"."get_trial_status"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_analytics_rcp"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  result jsonb;
begin

  with base as (
    select
      coalesce(user_id, '00000000-0000-0000-0000-000000000000'::uuid) as user_id,
      device_id,
      device_type,
      pathname,
      referrer,
      visited_at
    from public.page_view_logs
  ),

  -- =====================================================
  -- 👤 USER LEVEL
  -- =====================================================

  activity as (
    select
      user_id,
      jsonb_agg(
        jsonb_build_object(
          'visited_at', visited_at,
          'device_id', device_id,
          'pathname', pathname,
          'referrer', referrer
        ) order by visited_at
      ) as activity
    from base
    group by user_id
  ),

  devices as (
    select
      user_id,
      jsonb_agg(distinct jsonb_build_object(
        'device_id', device_id,
        'device_type', device_type
      )) as devices
    from base
    group by user_id
  ),

  device_totals as (
    select user_id, device_type, count(*) as cnt
    from base
    group by user_id, device_type
  ),

  device_usage as (
    select
      dt.user_id,
      jsonb_object_agg(dt.device_type, round(dt.cnt * 100.0 / totals.total)::int) as device_usage_percentage
    from device_totals dt
    join (
      select user_id, sum(cnt) as total
      from device_totals
      group by user_id
    ) totals on dt.user_id = totals.user_id
    group by dt.user_id
  ),

  top_paths as (
    select user_id,
           jsonb_agg(jsonb_build_object('pathname', pathname, 'visits', visits) 
                     order by visits desc) as most_visited_paths
    from (
      select user_id, pathname, count(*) as visits
      from base
      group by user_id, pathname
    ) t
    group by user_id
  ),

  hourly_visits as (
    select
      user_id,
      to_char(visited_at, 'HH24') || ':00-' || to_char(visited_at + interval '1 hour', 'HH24') || ':00' as hour_range,
      count(*) as visits
    from base
    group by user_id, hour_range
  ),

  ranked_hours as (
    select *,
           row_number() over (partition by user_id order by visits desc) as rn
    from hourly_visits
  ),

  visits_per_hour as (
    select
      user_id,
      jsonb_object_agg(hour_range, visits) as visits_per_hour,
      max(hour_range) filter (where rn = 1) as most_active_hour
    from ranked_hours
    group by user_id
  ),

  -- =====================================================
  -- SUMMARY LEVEL
  -- =====================================================

  device_usage_summary as (
    select jsonb_object_agg(device_type, percentage) as device_usage_percentage
    from (
      select device_type, round(count(*) * 100.0 / total)::int as percentage
      from base
      cross join (select count(*) as total from base) t
      group by device_type, total
    ) s
  ),

  top_paths_summary as (
    select jsonb_agg(jsonb_build_object('pathname', pathname, 'visits', visits) order by visits desc) as most_visited_paths
    from (
      select pathname, count(*) as visits
      from base
      group by pathname
      order by visits desc
      limit 5
    ) s
  )

  select jsonb_build_object(
           'users', jsonb_agg(
             jsonb_build_object(
               'user_id', nullif(a.user_id, '00000000-0000-0000-0000-000000000000'::uuid),
               'full_name', e.full_name,
               'email', e.email,
               'devices', d.devices,
               'device_usage_percentage', du.device_usage_percentage,
               'activity', a.activity,
               'most_visited_paths', tp.most_visited_paths,
               'visits_per_hour', vph.visits_per_hour,
               'most_active_hour', vph.most_active_hour
             )
           ),
           'summary', jsonb_build_object(
             'total_page_views', (select count(*) from base),
             'unique_users', (select count(distinct user_id) from base),
             'unique_devices', (select count(distinct device_id) from base),
             'device_usage_percentage', (select device_usage_percentage from device_usage_summary),
             'most_visited_paths', (select most_visited_paths from top_paths_summary)
           )
         )
  into result
  from activity a
  left join devices d on d.user_id = a.user_id
  left join device_usage du on du.user_id = a.user_id
  left join top_paths tp on tp.user_id = a.user_id
  left join visits_per_hour vph on vph.user_id = a.user_id
  left join employees e on e.auth_user_id = a.user_id  -- <--- JOIN con employees para nombre y correo

  ;

  return result;

end;
$$;


ALTER FUNCTION "public"."get_user_analytics_rcp"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_insights"() RETURNS TABLE("user_id" "uuid", "device_event_type" "text", "device_type" "text", "os" "text", "browser" "text", "last_signup" timestamp with time zone, "onboarding_step" "text", "onboarding_status" "text", "last_page_visited" "text", "page_visited_at" timestamp with time zone)
    LANGUAGE "sql"
    AS $$
  with last_device as (
    select distinct on (user_id)
      user_id,
      event_type as device_event_type,
      device_type,
      os,
      browser,
      created_at as last_signup
    from public.user_device_logs
    where event_type = 'signup'
    order by user_id, created_at desc
  ),

  last_onboarding as (
    select distinct on (user_id, step)
      user_id,
      step as onboarding_step,
      status as onboarding_status,
      created_at
    from public.user_onboarding_logs
    order by user_id, step, created_at desc
  ),

  last_page as (
    select distinct on (user_id)
      user_id,
      pathname as last_page_visited,
      visited_at as page_visited_at
    from public.page_view_logs
    where user_id is not null
    order by user_id, visited_at desc
  )

  select
    d.user_id,
    d.device_event_type,
    d.device_type,
    d.os,
    d.browser,
    d.last_signup,
    o.onboarding_step,
    o.onboarding_status,
    p.last_page_visited,
    p.page_visited_at
  from last_device d
  left join last_onboarding o on o.user_id = d.user_id
  left join last_page p on p.user_id = d.user_id
  order by d.last_signup desc;
$$;


ALTER FUNCTION "public"."get_user_insights"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_progress"() RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
    v_uid uuid := auth.uid();
    v_business_id uuid;
    v_products_count int;
    v_sales_count int;
    v_cash_closed_count int;
    v_last_sale timestamptz;
    v_last_product timestamptz;
    v_last_cash_closed timestamptz;
begin
    if v_uid is null then
        raise exception 'AUTH_NOT_AUTHENTICATED';
    end if;

    set local row_security = off;

    -- OBTENER EL BUSINESS_ID DEL USUARIO
    select id
    into v_business_id
    from business
    where auth_user_id = v_uid
    limit 1;

    if not found then
        raise exception 'BUSINESS_NOT_FOUND';
    end if;

    -- PRODUCT COUNT (activos, todas las tiendas del negocio)
    select count(*)
    into v_products_count
    from products p
    join stores s on s.id = p.store_id
    where s.business_id = v_business_id
      and p.status = 'active';

    -- ULTIMO PRODUCTO CREADO
    select max(p.created_at)
    into v_last_product
    from products p
    join stores s on s.id = p.store_id
    where s.business_id = v_business_id;

    -- SALES COUNT (completadas, todas las tiendas y cajas del negocio)
    select count(*)
    into v_sales_count
    from sales s
    join stores st on st.id = s.store_id
    where st.business_id = v_business_id
      and s.status = 'completed';

    -- ULTIMA VENTA COMPLETADA
    select max(s.created_at)
    into v_last_sale
    from sales s
    join stores st on st.id = s.store_id
    where st.business_id = v_business_id
      and s.status = 'completed';

    -- 🔥 CASH REGISTER CLOSED (CONTAR SOLO LAS ÚLTIMAS 2 SESIONES CERRADAS)
    select count(*)
    into v_cash_closed_count
    from (
        select cs.id
        from cash_sessions cs
        join cash_registers cr on cr.id = cs.cash_register_id
        join stores st on st.id = cr.store_id
        where st.business_id = v_business_id
          and cs.status = 'closed'
        order by cs.closed_at desc
        limit 2
    ) t;

    -- ULTIMA SESION CERRADA
    select max(cs.closed_at)
    into v_last_cash_closed
    from cash_sessions cs
    join cash_registers cr on cr.id = cs.cash_register_id
    join stores st on st.id = cr.store_id
    where st.business_id = v_business_id
      and cs.status = 'closed';

    -- RESPONSE
    return json_build_object(
        'products', json_build_object(
            'completed', v_products_count,
            'last_created_at', v_last_product
        ),
        'sales', json_build_object(
            'completed', v_sales_count,
            'last_completed_at', v_last_sale
        ),
        'cash_register', json_build_object(
            'completed', v_cash_closed_count,
            'last_closed_at', v_last_cash_closed
        )
    );
end;
$$;


ALTER FUNCTION "public"."get_user_progress"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_progress"("p_store_id" "uuid", "p_cash_register_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
    v_uid uuid := auth.uid();
    v_employee employees;
    v_store stores;
    v_cash_register cash_registers;
    v_products_count int;
    v_sales_count int;
    v_cash_closed boolean;
begin
    if v_uid is null then
        raise exception 'AUTH_NOT_AUTHENTICATED';
    end if;

    set local row_security = off;

    -- EMPLOYEE
    select *
    into v_employee
    from employees
    where auth_user_id = v_uid
      and store_id = p_store_id
    limit 1;

    if not found then
        raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;

    -- STORE
    select *
    into v_store
    from stores
    where id = p_store_id
      and is_active = true
    limit 1;

    if not found then
        raise exception 'STORE_NOT_FOUND';
    end if;

    -- CASH REGISTER
    select *
    into v_cash_register
    from cash_registers
    where id = p_cash_register_id
      and store_id = p_store_id
      and is_active = true
    limit 1;

    if not found then
        raise exception 'CASH_REGISTER_NOT_FOUND';
    end if;

    -- PRODUCT COUNT (activos)
    select count(*)
    into v_products_count
    from products
    where store_id = p_store_id
      and status = 'active';

    -- SALES COUNT (ventas completadas en esta caja, sin importar sesión)
    select count(*)
    into v_sales_count
    from sales
    where store_id = p_store_id
      and cash_register_id = p_cash_register_id
      and status = 'completed';

    -- CASH REGISTER CLOSED? (true si hay al menos una sesión cerrada)
    select exists (
        select 1
        from cash_sessions
        where cash_register_id = p_cash_register_id
          and status = 'closed'
        limit 1
    )
    into v_cash_closed;

    -- RESPONSE
    return json_build_object(
        'products', json_build_object(
            'completed', v_products_count
        ),
        'sales', json_build_object(
            'completed', v_sales_count
        ),
        'cash_register', json_build_object(
            'closed', v_cash_closed
        )
    );
end;
$$;


ALTER FUNCTION "public"."get_user_progress"("p_store_id" "uuid", "p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_stores"() RETURNS TABLE("id" "uuid", "business_id" "uuid", "name" "text", "address" "text", "phone" "text", "logo_url" "text", "country" "text", "city" "text", "currency_code" "text", "is_active" boolean, "created_at" timestamp with time zone, "updated_at" timestamp with time zone, "is_owner" boolean, "employee_id" "uuid", "name_employee" "text", "employee_role" "public"."employee_role", "requieres_pin_cash_register" boolean)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  return query
  select 
    s.id,
    s.business_id,
    s.name,
    s.address,
    s.phone,
    s.logo_url,
    s.country,
    s.city,
    s.currency_code,
    s.is_active,
    s.created_at,
    s.updated_at,
    (b.auth_user_id = v_uid) as is_owner,
    e.id as employee_id,
    e.full_name as name_employee,
    e.role as employee_role,
    e.requieres_pin_cash_register -- 🛠️ Consistente con la tabla
  from stores s
  join business b on b.id = s.business_id
  left join employees e on e.store_id = s.id and e.auth_user_id = v_uid
  where
    b.auth_user_id = v_uid
    or
    s.id in (
      select emp.store_id
      from employees emp
      where emp.auth_user_id = v_uid
    )
  order by s.created_at desc;
end;
$$;


ALTER FUNCTION "public"."get_user_stores"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_summary"() RETURNS "jsonb"
    LANGUAGE "plpgsql"
    AS $$
declare
  result jsonb;
begin
  -- 1) Device summary
  with device_summary as (
    select
      event_type,
      device_type,
      count(*) as total
    from public.user_device_logs
    group by event_type, device_type
  ),
  signup_no_login as (
    select
      s.user_id,
      s.created_at as signup_at
    from public.user_device_logs s
    where s.event_type = 'signup'
      and not exists (
        select 1
        from public.user_device_logs l
        where l.user_id = s.user_id
          and l.event_type = 'login'
      )
  ),
  onboarding_funnel as (
    select
      step,
      count(*) filter (where status = 'started') as started,
      count(*) filter (where status = 'completed') as completed
    from public.user_onboarding_logs
    group by step
    order by step
  ),
  last_pages as (
    select distinct on (pv.user_id)
      pv.user_id,
      pv.pathname,
      pv.visited_at
    from public.page_view_logs pv
    where pv.user_id is not null
    order by pv.user_id, pv.visited_at desc
  ),
  anon_visitors as (
    select
      device_id,
      count(*) as total_pages,
      min(visited_at) as first_visit,
      max(visited_at) as last_visit
    from public.page_view_logs
    where user_id is null
    group by device_id
    order by last_visit desc
  ),
  pages_before_signup as (
    select
      pv.pathname,
      count(*) as total
    from public.page_view_logs pv
    join public.user_device_logs ud
      on pv.user_id = ud.user_id
    where ud.event_type = 'signup'
      and pv.visited_at <= ud.created_at
    group by pv.pathname
    order by total desc
  ),
  returning_users as (
    select
      user_id,
      count(*) as total_logins,
      min(created_at) as first_login,
      max(created_at) as last_login
    from public.user_device_logs
    where event_type = 'login'
    group by user_id
  )

  select jsonb_build_object(
    'device_summary', coalesce((select jsonb_agg(to_jsonb(device_summary)) from device_summary), '[]'::jsonb),
    'signup_no_login', coalesce((select jsonb_agg(to_jsonb(signup_no_login)) from signup_no_login), '[]'::jsonb),
    'onboarding_funnel', coalesce((select jsonb_agg(to_jsonb(onboarding_funnel)) from onboarding_funnel), '[]'::jsonb),
    'last_pages', coalesce((select jsonb_agg(to_jsonb(last_pages)) from last_pages), '[]'::jsonb),
    'anon_visitors', coalesce((select jsonb_agg(to_jsonb(anon_visitors)) from anon_visitors), '[]'::jsonb),
    'pages_before_signup', coalesce((select jsonb_agg(to_jsonb(pages_before_signup)) from pages_before_signup), '[]'::jsonb),
    'returning_users', coalesce((select jsonb_agg(to_jsonb(returning_users)) from returning_users), '[]'::jsonb)
  ) into result;

  return result;
end;
$$;


ALTER FUNCTION "public"."get_user_summary"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_waste_report"("p_store_id" "uuid", "p_start_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_end_date" timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS TABLE("product_id" "uuid", "product_name" "text", "total_quantity" numeric, "total_cost" numeric)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  return query
  select
    sm.product_id,
    p.name,
    sum(sm.quantity) as total_quantity,
    sum(coalesce(sm.unit_cost, p.cost_price, 0) * sm.quantity) as total_cost
  from stock_movements sm
  join products p on p.id = sm.product_id
  where sm.store_id = p_store_id
    and sm.type = 'out'
    and sm.reason in ('expired', 'damaged', 'lost')
    and (p_start_date is null or sm.created_at >= p_start_date)
    and (p_end_date is null or sm.created_at <= p_end_date)
  group by sm.product_id, p.name
  order by total_cost desc;
end;
$$;


ALTER FUNCTION "public"."get_waste_report"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_waste_report_detailed"("p_store_id" "uuid", "p_start_date" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_end_date" timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS TABLE("movement_id" "uuid", "product_name" "text", "batch_id" "uuid", "expiration_date" "date", "quantity" numeric, "unit_cost" numeric, "reason" "text", "created_at" timestamp with time zone, "employee_name" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  return query
  select
    sm.id,
    p.name,
    sm.batch_id,
    pb.expiration_date::date,   -- ✅ CAST EXPLÍCITO
    sm.quantity,
    coalesce(sm.unit_cost, p.cost_price),
    sm.reason,
    sm.created_at,
    e.full_name
  from stock_movements sm
  join products p on p.id = sm.product_id
  left join product_batches pb on pb.id = sm.batch_id
  left join employees e on e.id = sm.created_by
  where sm.store_id = p_store_id
    and sm.type = 'out'
    and sm.reason in ('expired', 'damaged', 'lost')
    and (p_start_date is null or sm.created_at >= p_start_date)
    and (p_end_date is null or sm.created_at <= p_end_date)
  order by sm.created_at desc;
end;
$$;


ALTER FUNCTION "public"."get_waste_report_detailed"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_waste_vs_sales_summary"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_sales numeric := 0;
  v_waste numeric := 0;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  -- 💰 Ventas
  select coalesce(sum(grand_total), 0)
  into v_sales
  from sales
  where store_id = p_store_id
    and status = 'completed'
    and created_at between p_start_date and p_end_date;

  -- 📉 Merma
  select coalesce(sum(coalesce(sm.unit_cost, p.cost_price, 0) * sm.quantity), 0)
  into v_waste
  from stock_movements sm
  join products p on p.id = sm.product_id
  where sm.store_id = p_store_id
    and sm.type = 'out'
    and sm.reason in ('expired', 'damaged', 'lost')
    and sm.created_at between p_start_date and p_end_date;

  return json_build_object(
    'sales_total', v_sales,
    'waste_total', v_waste,
    'waste_percentage',
      case
        when v_sales > 0 then round((v_waste / v_sales) * 100, 2)
        else 0
      end
  );
end;
$$;


ALTER FUNCTION "public"."get_waste_vs_sales_summary"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_monthly_plan_change"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
declare
  current_month int := extract(month from now());
  current_year int := extract(year from now());
begin
  -- 🚦 Solo procesar si cambió el plan y la suscripción está activa
  if new.provider_price_id is distinct from old.provider_price_id
     and new.status = 'active' then

    -- 📅 Si es el mismo mes y año → incrementar contador
    if old.last_change_month = current_month and old.last_change_year = current_year then
      new.monthly_changes := coalesce(old.monthly_changes, 0) + 1;
    else
      -- 🆕 Nuevo mes → reiniciar contador
      new.monthly_changes := 1;
      new.last_change_month := current_month;
      new.last_change_year := current_year;
    end if;

    -- 🕒 Registrar momento del cambio
    new.last_changed_at := now();
  end if;

  -- 🔄 Siempre actualizar updated_at
  new.updated_at := now();

  return new;
end;
$$;


ALTER FUNCTION "public"."handle_monthly_plan_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_or_update_device_details"("p_device_id" "uuid", "p_user_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") RETURNS "void"
    LANGUAGE "plpgsql"
    AS $$
begin
  insert into public.user_device_details (
    device_id,
    user_id,
    device_type,
    os,
    os_version,
    browser,
    browser_version,
    screen_width,
    screen_height,
    pixel_ratio,
    cpu_cores,
    memory_gb,
    language,
    timezone,
    dark_mode,
    touch_support,
    cookies_enabled,
    online,
    connection_effective,
    updated_at
  )
  values (
    p_device_id,
    p_user_id,
    p_device_type,
    p_os,
    p_os_version,
    p_browser,
    p_browser_version,
    p_screen_width,
    p_screen_height,
    p_pixel_ratio,
    p_cpu_cores,
    p_memory_gb,
    p_language,
    p_timezone,
    p_dark_mode,
    p_touch_support,
    p_cookies_enabled,
    p_online,
    p_connection_effective,
    now()
  )
  on conflict (device_id)
  do update set
    user_id = excluded.user_id,
    device_type = excluded.device_type,
    os = excluded.os,
    os_version = excluded.os_version,
    browser = excluded.browser,
    browser_version = excluded.browser_version,
    screen_width = excluded.screen_width,
    screen_height = excluded.screen_height,
    pixel_ratio = excluded.pixel_ratio,
    cpu_cores = excluded.cpu_cores,
    memory_gb = excluded.memory_gb,
    language = excluded.language,
    timezone = excluded.timezone,
    dark_mode = excluded.dark_mode,
    touch_support = excluded.touch_support,
    cookies_enabled = excluded.cookies_enabled,
    online = excluded.online,
    connection_effective = excluded.connection_effective,
    updated_at = now();
end;
$$;


ALTER FUNCTION "public"."insert_or_update_device_details"("p_device_id" "uuid", "p_user_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_page_view_log"("p_device_id" "uuid", "p_device_type" "text", "p_pathname" "text", "p_referrer" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    insert into public.page_view_logs (
        user_id,
        device_id,
        device_type,
        pathname,
        referrer
    )
    values (
        auth.uid(),
        p_device_id,
        p_device_type,
        p_pathname,
        p_referrer
    );
end;
$$;


ALTER FUNCTION "public"."insert_page_view_log"("p_device_id" "uuid", "p_device_type" "text", "p_pathname" "text", "p_referrer" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_action_log"("p_action" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    insert into public.user_action_logs (
        user_id,
        device_id,
        action,
        device_type,
        metadata
    )
    values (
        auth.uid(),
        p_device_id,
        p_action,
        p_device_type,
        p_metadata
    );
end;
$$;


ALTER FUNCTION "public"."insert_user_action_log"("p_action" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_device_if_not_exists"("p_device_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    -- solo insert si no existe
    if not exists (
        select 1 
        from public.user_device_details
        where device_id = p_device_id
    ) then
        insert into public.user_device_details (
            device_id,
            user_id,
            device_type,
            os,
            os_version,
            browser,
            browser_version,
            screen_width,
            screen_height,
            pixel_ratio,
            cpu_cores,
            memory_gb,
            language,
            timezone,
            dark_mode,
            touch_support,
            cookies_enabled,
            online,
            connection_effective,
            created_at,
            updated_at
        )
        values (
            p_device_id,
            auth.uid(),
            p_device_type,
            p_os,
            p_os_version,
            p_browser,
            p_browser_version,
            p_screen_width,
            p_screen_height,
            p_pixel_ratio,
            p_cpu_cores,
            p_memory_gb,
            p_language,
            p_timezone,
            p_dark_mode,
            p_touch_support,
            p_cookies_enabled,
            p_online,
            p_connection_effective,
            now(),
            now()
        );
    end if;
end;
$$;


ALTER FUNCTION "public"."insert_user_device_if_not_exists"("p_device_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_device_log"("p_device_id" "uuid", "p_event_type" "text", "p_device_type" "text", "p_os" "text", "p_browser" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    insert into public.user_device_logs (
        user_id,
        device_id,
        event_type,
        device_type,
        os,
        browser
    )
    values (
        auth.uid(),
        p_device_id,
        p_event_type,
        p_device_type,
        p_os,
        p_browser
    );
end;
$$;


ALTER FUNCTION "public"."insert_user_device_log"("p_device_id" "uuid", "p_event_type" "text", "p_device_type" "text", "p_os" "text", "p_browser" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_error_log"("p_error_type" "text", "p_error_code" "text", "p_message" "text", "p_context" "text", "p_severity" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    insert into public.user_error_logs (
        user_id,
        device_id,
        error_type,
        error_code,
        message,
        context,
        severity,
        device_type,
        metadata,
        created_at
    )
    values (
        auth.uid(),
        p_device_id,
        p_error_type,
        p_error_code,
        p_message,
        p_context,
        p_severity,
        p_device_type,
        p_metadata,
        now()
    );
end;
$$;


ALTER FUNCTION "public"."insert_user_error_log"("p_error_type" "text", "p_error_code" "text", "p_message" "text", "p_context" "text", "p_severity" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_network_log"("p_connection_type" "text", "p_context" "text", "p_device_id" "uuid", "p_device_type" "text", "p_downlink" numeric, "p_effective_type" "text", "p_rtt" numeric) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
begin
    insert into public.user_network_logs (
        user_id,
        device_id,
        connection_type,
        effective_type,
        downlink,
        rtt,
        context,
        device_type
    )
    values (
        auth.uid(),
        p_device_id,
        p_connection_type,
        p_effective_type,
        p_downlink,
        p_rtt,
        p_context,
        p_device_type
    );
end;
$$;


ALTER FUNCTION "public"."insert_user_network_log"("p_connection_type" "text", "p_context" "text", "p_device_id" "uuid", "p_device_type" "text", "p_downlink" numeric, "p_effective_type" "text", "p_rtt" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_user_onboarding_log"("p_step" "text", "p_status" "text", "p_device_type" "text", "p_device_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
    -- Si es 'started', solo insertar si no existe ya
    IF p_status = 'started' THEN
        INSERT INTO public.user_onboarding_logs (
            user_id,
            device_id,
            step,
            status,
            device_type
        )
        SELECT
            auth.uid(),
            p_device_id,
            p_step,
            p_status,
            p_device_type
        WHERE NOT EXISTS (
            SELECT 1 
            FROM public.user_onboarding_logs
            WHERE user_id = auth.uid()
              AND step = p_step
              AND status = 'started'
        );
    ELSE
        -- Si es 'completed', insertar siempre
        INSERT INTO public.user_onboarding_logs (
            user_id,
            device_id,
            step,
            status,
            device_type
        )
        VALUES (
            auth.uid(),
            p_device_id,
            p_step,
            p_status,
            p_device_type
        );
    END IF;
END;
$$;


ALTER FUNCTION "public"."insert_user_onboarding_log"("p_step" "text", "p_status" "text", "p_device_type" "text", "p_device_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text" DEFAULT 'Empleado'::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_business uuid;
  v_emp_id uuid;
begin
  select business_id into v_business from stores where id = p_store_id;
  if v_business is null then
    raise exception 'Store not found';
  end if;

  if not app.is_owner(v_business) then
    raise exception 'Only owner can invite employees';
  end if;

  insert into employees (store_id, business_id, auth_user_id, full_name, email, role, is_active)
  values (p_store_id, v_business, null, p_full_name, p_email, p_role, true)
  returning id into v_emp_id;

  return v_emp_id;
end;
$$;


ALTER FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text", "p_auth_user_id" "uuid" DEFAULT NULL::"uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_business business;
  v_emp_id uuid;
  v_plan json;
  v_total_employees int;
  v_max_employees int;
  v_exists boolean;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  -- 🏬 Verificar tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 👑 Verificar si el usuario actual es el dueño del negocio de la tienda
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  if v_business.id is null then
    raise exception 'ACCESS_NOT_OWNER';
  end if;

  -- 💳 Obtener el plan actual del negocio propietario
  v_plan := get_current_plan(p_store_id);
  v_max_employees := (v_plan->>'max_employees')::int;

  if v_max_employees is null or v_max_employees <= 0 then
    raise exception 'PLAN_INVALID_EMPLOYEE_LIMIT';
  end if;

  -- 📊 Contar empleados activos del negocio
  select count(*) into v_total_employees
from employees e
where e.store_id = p_store_id
  and e.is_active = true;

  if v_total_employees >= v_max_employees then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  -- 🔎 Verificar duplicados en la tienda
  select exists(
    select 1
    from employees e
    where e.store_id = p_store_id
      and (
        lower(e.email) = lower(p_email)
        or (p_auth_user_id is not null and e.auth_user_id = p_auth_user_id)
      )
      and e.is_active = true
  ) into v_exists;

  if v_exists then
    raise exception 'EMPLOYEE_EXISTS';
  end if;

  -- ✅ Crear nuevo empleado
  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    full_name,
    email,
    role,
    is_active,
    created_at
  )
  values (
    p_store_id,
    v_store.business_id,
    p_auth_user_id,
    p_full_name,
    lower(p_email),
    p_role,
    true,
    now()
  )
  returning id into v_emp_id;

  return v_emp_id;
end;
$$;


ALTER FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text", "p_auth_user_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") RETURNS TABLE("id" "uuid", "name" "text", "description" "text", "monthly_price" numeric, "yearly_price" numeric, "max_stores" integer, "max_cash_registers" integer, "max_employees" integer, "max_categories" integer, "max_products" integer, "max_stock_movements" integer, "max_sales_per_month" integer, "support_level" "text", "employee_photo" boolean, "product_image" boolean, "employee_cards" boolean, "watermark_free_receipts" boolean, "stripe_product_id_prod" "text", "stripe_price_id_prod" "text", "stripe_yearly_price_id_prod" "text", "stripe_product_id_test" "text", "stripe_price_id_test" "text", "stripe_yearly_price_id_test" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp public.employees;
begin
  v_emp := public.require_owner_session(p_store_id, p_employee_id);

  return query
  select
    p.id,
    p.name,
    p.description,
    p.monthly_price,
    p.yearly_price,
    p.max_stores,
    p.max_cash_registers,
    p.max_employees,
    p.max_categories,
    p.max_products,
    p.max_stock_movements,
    p.max_sales_per_month,
    p.support_level,
    p.employee_photo,
    p.product_image,
    p.employee_cards,
    p.watermark_free_receipts,
    p.stripe_product_id_prod,
    p.stripe_price_id_prod,
    p.stripe_yearly_price_id_prod,
    p.stripe_product_id_test,
    p.stripe_price_id_test,
    p.stripe_yearly_price_id_test
  from public.plans p
  order by p.monthly_price asc, p.name asc;
end;
$$;


ALTER FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_subscription_change"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  -- Solo actúa si cambió el plan o el estado
  if old.plan_id is distinct from new.plan_id or old.status is distinct from new.status then

    -- 🧠 Actualizar los campos "last_*" directamente sobre NEW (seguro en BEFORE UPDATE)
    new.last_plan_id := old.plan_id;
    new.last_status := old.status;

    if new.status = 'free' and old.status in ('active','trialing') then
      new.last_canceled_at := now();
    end if;

    -- 🧾 Insertar o sobrescribir el único registro en subscription_history
    insert into subscription_history (
      business_id,
      provider_customer_id,
      old_plan_id,
      new_plan_id,
      change_type,
      changed_at
    )
    values (
      new.business_id,
      new.provider_customer_id,
      old.plan_id,
      new.plan_id,
      case
        when new.status = 'free' and old.status in ('active','trialing') then 'cancel'
        when new.status = 'active' and old.status = 'trialing' then 'trial_end'
        when new.plan_id is distinct from old.plan_id and new.status = 'active' then 'upgrade'
        else 'reactivation'
      end,
      now()
    )
    on conflict (business_id) do update
      set old_plan_id = excluded.old_plan_id,
          new_plan_id = excluded.new_plan_id,
          change_type = excluded.change_type,
          changed_at = excluded.changed_at;

  end if;

  return new;
end;
$$;


ALTER FUNCTION "public"."log_subscription_change"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_subscription_event"("p_subscription_id" "uuid", "p_environment" "text", "p_provider_event_id" "text", "p_provider_event_type" "text", "p_provider" "text", "p_payload" "jsonb", "p_old_status" "text" DEFAULT NULL::"text", "p_new_status" "text" DEFAULT NULL::"text", "p_old_billing_tier_id" "uuid" DEFAULT NULL::"uuid", "p_new_billing_tier_id" "uuid" DEFAULT NULL::"uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_env text := lower(coalesce(p_environment, 'live'));
begin
  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  if p_provider_event_id is null or length(p_provider_event_id) = 0 then
    raise exception 'ERROR_MISSING_EVENT_ID';
  end if;

  if p_provider_event_type is null or length(p_provider_event_type) = 0 then
    raise exception 'ERROR_MISSING_EVENT_TYPE';
  end if;

  insert into public.subscription_events (
    subscription_id,
    provider,
    environment,
    provider_event_id,
    provider_event_type,
    old_status,
    new_status,
    old_billing_tier_id,
    new_billing_tier_id,
    payload
  )
  values (
    p_subscription_id,
    coalesce(p_provider, 'stripe'),
    v_env,
    p_provider_event_id,
    p_provider_event_type,
    p_old_status,
    p_new_status,
    p_old_billing_tier_id,
    p_new_billing_tier_id,
    coalesce(p_payload, '{}'::jsonb)
  )
  on conflict (provider_event_id, environment) do nothing;

  return jsonb_build_object('ok', true);
end;
$$;


ALTER FUNCTION "public"."log_subscription_event"("p_subscription_id" "uuid", "p_environment" "text", "p_provider_event_id" "text", "p_provider_event_type" "text", "p_provider" "text", "p_payload" "jsonb", "p_old_status" "text", "p_new_status" "text", "p_old_billing_tier_id" "uuid", "p_new_billing_tier_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mark_batch_as_expired"("p_store_id" "uuid", "p_batch_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_batch product_batches;
begin
  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  select * into v_batch
  from product_batches
  where id = p_batch_id
    and store_id = p_store_id
  for update;

  if not found then
    raise exception 'BATCH_NOT_FOUND';
  end if;

  if v_batch.expiration_date >= current_date then
    raise exception 'BATCH_NOT_EXPIRED';
  end if;

  if v_batch.quantity <= 0 then
    return;
  end if;
  
  -- 🧾 Registrar movimiento de merma
  insert into stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    v_batch.product_id,
    v_batch.id,
    'out',
    v_batch.quantity,
    'expired',
    'product_batches',
    v_batch.id,
    v_emp.id
  );

  -- ❌ Vaciar batch
  update product_batches
  set quantity = 0,
      updated_at = now()
  where id = v_batch.id;
end;
$$;


ALTER FUNCTION "public"."mark_batch_as_expired"("p_store_id" "uuid", "p_batch_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mark_payment_failed"("p_account_id" "uuid", "p_environment" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_env text := lower(coalesce(p_environment, 'live'));
  v_existing public.account_subscriptions;
begin
  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  if p_account_id is null then
    raise exception 'ERROR_MISSING_ACCOUNT_ID';
  end if;

  select s.*
    into v_existing
  from public.account_subscriptions s
  where s.account_id = p_account_id
  limit 1;

  if v_existing.id is null then
    raise exception 'ERROR_SUBSCRIPTION_NOT_FOUND';
  end if;

  update public.account_subscriptions
  set
    previous_status = case when v_existing.status is distinct from 'past_due' then v_existing.status else previous_status end,
    previous_changed_at = case when v_existing.status is distinct from 'past_due' then now() else previous_changed_at end,

    status = 'past_due',
    environment = v_env,
    updated_at = now()
  where id = v_existing.id;

  return jsonb_build_object('ok', true, 'subscription_id', v_existing.id);
end;
$$;


ALTER FUNCTION "public"."mark_payment_failed"("p_account_id" "uuid", "p_environment" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mark_payment_succeeded"("p_account_id" "uuid", "p_environment" "text", "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_env text := lower(coalesce(p_environment, 'live'));
  v_existing public.account_subscriptions;
begin
  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  if p_account_id is null then
    raise exception 'ERROR_MISSING_ACCOUNT_ID';
  end if;

  select s.*
    into v_existing
  from public.account_subscriptions s
  where s.account_id = p_account_id
  limit 1;

  if v_existing.id is null then
    raise exception 'ERROR_SUBSCRIPTION_NOT_FOUND';
  end if;

  update public.account_subscriptions
  set
    previous_status = case when v_existing.status is distinct from 'active' then v_existing.status else previous_status end,
    previous_changed_at = case when v_existing.status is distinct from 'active' then now() else previous_changed_at end,

    status = 'active',
    current_period_start = p_current_period_start,
    current_period_end = p_current_period_end,
    currency = p_currency,
    environment = v_env,
    updated_at = now()
  where id = v_existing.id;

  return jsonb_build_object('ok', true, 'subscription_id', v_existing.id);
end;
$$;


ALTER FUNCTION "public"."mark_payment_succeeded"("p_account_id" "uuid", "p_environment" "text", "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mark_subscription_canceled_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_canceled_at" timestamp with time zone) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_env text := lower(coalesce(p_environment, 'live'));
  v_existing public.account_subscriptions;
  v_starter_tier_id uuid;
begin
  if v_env not in ('test','live') then
    raise exception 'ERROR_INVALID_ENVIRONMENT';
  end if;

  if p_account_id is null then
    raise exception 'ERROR_MISSING_ACCOUNT_ID';
  end if;

  select t.id
    into v_starter_tier_id
  from public.billing_tiers t
  where t.code = 'starter'
    and t.is_active = true
  limit 1;

  if v_starter_tier_id is null then
    raise exception 'ERROR_TIER_STARTER_NOT_FOUND';
  end if;

  select s.*
    into v_existing
  from public.account_subscriptions s
  where s.account_id = p_account_id
  limit 1;

  if v_existing.id is null then
    raise exception 'ERROR_SUBSCRIPTION_NOT_FOUND';
  end if;

  update public.account_subscriptions
  set
    previous_billing_tier_id = v_existing.billing_tier_id,
    previous_status = v_existing.status,
    previous_period_end = v_existing.current_period_end,
    previous_changed_at = now(),

    billing_tier_id = v_starter_tier_id,
    status = 'starter',
    canceled_at = coalesce(p_canceled_at, now()),
    cancel_at_period_end = false,
    cancel_at = null,
    current_period_start = null,
    current_period_end = null,
    environment = v_env,
    updated_at = now()
  where id = v_existing.id;

  return jsonb_build_object('ok', true, 'subscription_id', v_existing.id);
end;
$$;


ALTER FUNCTION "public"."mark_subscription_canceled_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_canceled_at" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  -- No tener otro business
  select exists(select 1 from business b where b.auth_user_id = v_uid) into v_exists_business;
  if v_exists_business then
    raise exception 'User already owns a business';
  end if;

  -- No ser empleado activo de ningún business
  select exists(select 1 from employees e where e.auth_user_id = v_uid and e.is_active = true)
    into v_exists_employee;
  if v_exists_employee then
    raise exception 'User is already an employee of a business';
  end if;

  -- Crear business (USD y 0% por defecto se aplican en store)
  insert into business (auth_user_id, name)
  values (v_uid, coalesce(p_business_name,'My Business'))
  returning id into v_business_id;

  -- Store principal
  insert into stores (business_id, name, default_tax, currency_code, country, is_active)
  values (v_business_id, coalesce(p_store_name,'Main Store'), 0.00, 'USD', 'US', true)
  returning id into v_store_id;

  -- Owner employee
  insert into employees (store_id, business_id, auth_user_id, full_name, role, is_active)
  values (v_store_id, v_business_id, v_uid, 'Owner', 'owner', true)
  returning id into v_employee_id;

  -- Caja inicial
  insert into cash_registers (store_id, name, is_active)
  values (v_store_id, 'Main Register', true)
  returning id into v_register_id;

  return v_business_id;
end;
$$;


ALTER FUNCTION "public"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."open_cash_register"("p_cash_register_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_self employees;
  v_register cash_registers;
  v_store stores;
begin
  set local row_security = off;

  select * into v_register from cash_registers where id = p_cash_register_id;
  if not found then raise exception 'CASH_REGISTER_NOT_FOUND'; end if;
  if not v_register.is_active then raise exception 'CASH_REGISTER_INACTIVE'; end if;

  select * into v_store from stores where id = v_register.store_id;
  if not v_store.is_active then raise exception 'STORE_INACTIVE'; end if;

  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED';
  end if;

  if (v_self.role in ('admin', 'cashier')) and not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  insert into cash_sessions (store_id, cash_register_id, opened_by)
  values (v_store.id, p_cash_register_id, v_self.id);
end;
$$;


ALTER FUNCTION "public"."open_cash_register"("p_cash_register_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_store uuid;
  v_session uuid;
  v_emp employees;
begin
  -- 🔍 Obtener la tienda asociada a la caja
  select store_id
  into v_store
  from cash_registers
  where id = p_cash_register_id
    and is_active = true;

  if v_store is null then
    raise exception 'Cash register not found or inactive';
  end if;

  -- 👤 Verificar empleado actual
  select * into v_emp
  from app.current_employee();

  if v_emp.id is null or v_emp.store_id <> v_store then
    raise exception 'You are not an employee of this store';
  end if;

  -- 🧾 Crear nueva sesión de caja
  insert into cash_sessions (
    store_id,
    cash_register_id,
    opened_by_employee_id,
    opening_cash,
    status
  )
  values (
    v_store,
    p_cash_register_id,
    v_emp.id,
    coalesce(p_opening_cash, 0),
    'open'
  )
  returning id into v_session;

  return v_session;
end;
$$;


ALTER FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric, "p_pin" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_store uuid;
  v_session uuid;
  v_emp employees;
  v_register cash_registers;
begin
  set local row_security = off;

  -- 🔍 Obtener caja y su tienda
  select *
  into v_register
  from public.cash_registers
  where id = p_cash_register_id
    and is_active = true;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_store := v_register.store_id;

  -- 👤 Obtener empleado actual en el contexto de la tienda
  select * into v_emp
  from app.current_employee_in_store(v_store);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🔐 Validar PIN si el empleado lo requiere y la caja tiene PIN
  if v_emp.requieres_pin_cash_register and v_register.pin_hash is not null then
    if p_pin is null then
      raise exception 'PIN_REQUIRED';
    end if;

    if not crypt(p_pin, v_register.pin_hash) = v_register.pin_hash then
      raise exception 'PIN_INVALID';
    end if;
  end if;

  -- 💵 Evitar duplicar sesión abierta
  if exists (
    select 1
    from public.cash_sessions
    where cash_register_id = p_cash_register_id
      and status = 'open'
  ) then
    raise exception 'SESSION_ALREADY_OPEN';
  end if;

  -- 🧾 Crear nueva sesión
  insert into public.cash_sessions (
    store_id,
    cash_register_id,
    opened_by_employee_id,
    opening_cash,
    status
  )
  values (
    v_store,
    p_cash_register_id,
    v_emp.id,
    coalesce(p_opening_cash, 0),
    'open'
  )
  returning id into v_session;

  return v_session;
end;
$$;


ALTER FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric, "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."print_sale_receipt"("p_sale_id" "uuid", "p_format" "text" DEFAULT 'ticket'::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  v_sale record;
  v_items jsonb := '[]'::jsonb;
  v_store record;
  v_emp record;
  v_result jsonb;
begin
  -- ✅ Obtener la venta principal
  select s.*, e.full_name as employee_name
  into v_sale
  from sales s
  left join employees e on e.id = s.employee_id
  where s.id = p_sale_id;

  if v_sale.id is null then
    raise exception 'SALE_NOT_FOUND';
  end if;

  -- ✅ Obtener tienda
  select * into v_store from stores where id = v_sale.store_id;

  -- ✅ Obtener ítems
  select jsonb_agg(
    jsonb_build_object(
      'name', si.name,
      'quantity', si.quantity,
      'unit_price', si.unit_price,
      'discount', si.discount_amount,
      'tax', si.tax_amount,
      'total', (si.quantity * si.unit_price) - si.discount_amount + si.tax_amount
    )
  )
  into v_items
  from sale_items si
  where si.sale_id = p_sale_id;

  -- ✅ Armar respuesta JSON sin business
  v_result := jsonb_build_object(
    'sale', jsonb_build_object(
      'id', v_sale.id,
      'status', v_sale.status,
      'date', v_sale.paid_at,
      'subtotal', v_sale.subtotal,
      'discount_total', v_sale.discount_total,
      'tax_total', v_sale.tax_total,
      'grand_total', v_sale.grand_total,
      'payment_method', v_sale.payment_method,
      'payment_amount', v_sale.payment_amount,
      'currency', v_sale.currency_code
    ),
    'store', jsonb_build_object(
      'name', v_store.name,
      'address', v_store.address,
      'phone', v_store.phone
    ),
    'employee', jsonb_build_object(
      'name', v_sale.employee_name
    ),
    'items', coalesce(v_items, '[]'::jsonb),
    'format', p_format
  );

  return v_result;
end;
$$;


ALTER FUNCTION "public"."print_sale_receipt"("p_sale_id" "uuid", "p_format" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."record_stripe_trial"("p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_business_id uuid;
begin
  -- 🧭 Intentar buscar el negocio por el customer_id
  select business_id
  into v_business_id
  from subscriptions
  where provider_customer_id = p_provider_customer_id
  order by created_at desc
  limit 1;

  -- Si no se encuentra por customer_id, intentar por subscription_id
  if v_business_id is null then
    select business_id
    into v_business_id
    from subscriptions
    where provider_subscription_id = p_provider_subscription_id
    order by created_at desc
    limit 1;
  end if;

  -- Validar resultado
  if v_business_id is null then
    raise notice '⚠️ No se encontró business_id para el cliente % ni para la suscripción %',
      p_provider_customer_id, p_provider_subscription_id;
    return;
  end if;

  -- 🧾 Actualizar la suscripción existente
  update subscriptions
  set
    provider = 'stripe',
    provider_customer_id = p_provider_customer_id,
    provider_subscription_id = p_provider_subscription_id,
    status = 'trialing',
    trial_start = p_trial_start,
    trial_end = p_trial_end,
    current_period_start = p_trial_start,
    current_period_end = p_trial_end,
    updated_at = now()
  where business_id = v_business_id;

  raise notice 'Trial registrado con Stripe. business_id=%, trial_end=%', v_business_id, p_trial_end;
end;
$$;


ALTER FUNCTION "public"."record_stripe_trial"("p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."record_stripe_trial"("p_business_id" "uuid", "p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  update subscriptions
  set
    provider = 'stripe',
    provider_customer_id = p_provider_customer_id,
    provider_subscription_id = p_provider_subscription_id,
    status = 'trialing',
    trial_start = p_trial_start,
    trial_end = p_trial_end,
    current_period_start = p_trial_start,
    current_period_end = p_trial_end,
    updated_at = now()
  where business_id = p_business_id;

  raise notice 'Trial registrado con Stripe. business_id=%, trial_end=%', p_business_id, p_trial_end;
end;
$$;


ALTER FUNCTION "public"."record_stripe_trial"("p_business_id" "uuid", "p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_id uuid;
begin
  -- 👤 Obtener empleado actual dentro de la tienda
  v_emp := app.current_employee_in_store(p_store);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not (v_emp.role = 'owner' or v_emp.role = 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  -- 📤 Registrar movimiento de salida
  insert into stock_movements (
    store_id,
    product_id,
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store,
    p_product,
    'out',
    p_qty,
    null,
    coalesce(p_reason, 'manual_remove'),
    v_emp.id
  )
  returning id into v_id;

  return v_id;
end;
$$;


ALTER FUNCTION "public"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."remove_stock_with_exp"("p_store_id" "uuid", "p_batch_id" "uuid", "p_qty" numeric, "p_reason" "text" DEFAULT 'manual_adjust'::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_batch product_batches;
  v_movement_id uuid;
begin
  set local row_security = off;

  -- 👤 Validar empleado
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if v_emp.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  if p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  -- 📦 Obtener batch (lock)
  select * into v_batch
  from product_batches
  where id = p_batch_id
    and store_id = p_store_id
  for update;

  if not found then
    raise exception 'BATCH_NOT_FOUND';
  end if;

  if v_batch.quantity < p_qty then
    raise exception 'INSUFFICIENT_BATCH_STOCK';
  end if;

  -- 📉 Descontar batch
  update product_batches
  set quantity = quantity - p_qty,
      updated_at = now()
  where id = v_batch.id;

  -- 🧾 Registrar movimiento
  insert into stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    v_batch.product_id,
    v_batch.id,
    'out',
    p_qty,
    p_reason,              -- damaged | lost | manual_adjust
    'product_batches',
    v_batch.id,
    v_emp.id
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;


ALTER FUNCTION "public"."remove_stock_with_exp"("p_store_id" "uuid", "p_batch_id" "uuid", "p_qty" numeric, "p_reason" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") RETURNS "public"."employees"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store public.stores;
  v_emp public.employees;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_store_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  -- store existe
  select * into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  -- match doble: employee.id + employee.auth_user_id = auth.uid()
  select * into v_emp
  from public.employees e
  where e.id = p_employee_id
    and e.store_id = p_store_id
    and e.auth_user_id = v_uid
  limit 1;

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED';
  end if;

  if v_emp.is_active is distinct from true then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_emp.is_fired is distinct from false then
    raise exception 'EMPLOYEE_FIRED';
  end if;

  -- Extra: coherencia business
  if v_emp.business_id is distinct from v_store.business_id then
    raise exception 'EMPLOYEE_STORE_MISMATCH';
  end if;

  return v_emp;
end;
$$;


ALTER FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") RETURNS "public"."employees"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp public.employees;
begin
  v_emp := public.require_employee_session(p_store_id, p_employee_id);

  if v_emp.role::text <> 'owner' then
    raise exception 'OWNER_REQUIRED';
  end if;

  return v_emp;
end;
$$;


ALTER FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_business_deep_stats"("p_business_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
declare
  result json;
begin
  select json_build_object(
    'business_id', b.id,
    'created_at', b.created_at,

    'owner', (
      select json_build_object(
        'name', e.full_name,
        'email', e.email,
        'phone', e.phone_number,
        'last_login', e.last_login_at
      )
      from employees e
      where e.business_id = b.id
        and e.role = 'owner'
      limit 1
    ),

    'subscription', json_build_object(
      'status', sub.status,
      'plan_id', sub.plan_id,
      'period_end', sub.current_period_end
    ),

    'stores', json_agg(
      json_build_object(
        'store_id', s.id,
        'name', s.name,
        'address', s.address,
        'phone', s.phone,
        'country', s.country,
        'city', s.city,
        'currency', s.currency_code,
        'is_active', s.is_active,

        'employees', (
          select count(*) from employees e where e.store_id = s.id
        ),
        'active_employees', (
          select count(*) from employees e
          where e.store_id = s.id and e.is_active
        ),

        'products', (
          select count(*) from products p where p.store_id = s.id
        ),
        'active_products', (
          select count(*) from products p
          where p.store_id = s.id and p.status = 'active'
        ),

        'stock_units', (
          select coalesce(sum(on_hand),0)
          from stock_items si
          where si.store_id = s.id
        ),

        'sales_total', (
          select coalesce(sum(grand_total),0)
          from sales sa
          where sa.store_id = s.id and sa.status = 'completed'
        ),

        'last_sale_at', (
          select max(created_at)
          from sales sa
          where sa.store_id = s.id
        )
      )
    )
  )
  into result
  from business b
  left join subscriptions sub on sub.business_id = b.id
  left join stores s on s.business_id = b.id
  where b.id = p_business_id
  group by b.id, sub.status, sub.plan_id, sub.current_period_end;

  return result;
end;
$$;


ALTER FUNCTION "public"."rpc_business_deep_stats"("p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_business_overview"() RETURNS TABLE("business_id" "uuid", "created_at" timestamp with time zone, "owner_name" "text", "owner_email" "text", "owner_phone" "text", "last_owner_login" timestamp with time zone, "stores_count" integer, "active_stores_count" integer, "employees_count" integer, "products_count" integer, "active_products_count" integer, "sales_count" integer, "total_sales" numeric, "last_sale_at" timestamp with time zone, "subscription_status" "text", "plan_id" "uuid", "currency_code" "text")
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    b.id as business_id,
    b.created_at,

    ow.full_name as owner_name,
    ow.email as owner_email,
    ow.phone_number as owner_phone,
    ow.last_login_at as last_owner_login,

    count(distinct s.id) as stores_count,
    count(distinct s.id) filter (where s.is_active) as active_stores_count,

    count(distinct e.id) as employees_count,

    count(distinct p.id) as products_count,
    count(distinct p.id) filter (where p.status = 'active') as active_products_count,

    count(distinct sa.id) as sales_count,
    coalesce(sum(sa.grand_total), 0) as total_sales,
    max(sa.created_at) as last_sale_at,

    sub.status as subscription_status,
    sub.plan_id,
    max(s.currency_code) as currency_code

  from business b

  /* OWNER */
  left join employees ow
    on ow.business_id = b.id
   and ow.role = 'owner'

  /* STORES */
  left join stores s on s.business_id = b.id

  /* EMPLOYEES */
  left join employees e on e.business_id = b.id

  /* PRODUCTS */
  left join products p on p.store_id = s.id

  /* SALES */
  left join sales sa
    on sa.business_id = b.id
   and sa.status = 'completed'

  /* SUBSCRIPTION */
  left join subscriptions sub on sub.business_id = b.id

  group by
    b.id,
    ow.full_name,
    ow.email,
    ow.phone_number,
    ow.last_login_at,
    sub.status,
    sub.plan_id;
$$;


ALTER FUNCTION "public"."rpc_business_overview"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_active_businesses"("p_days" integer DEFAULT 30) RETURNS TABLE("period" "date", "active_businesses" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    date_trunc('day', sa.created_at)::date as period,
    count(distinct sa.business_id) as active_businesses
  from sales sa
  where sa.status = 'completed'
    and sa.created_at >= now() - (p_days || ' days')::interval
  group by 1
  order by 1;
$$;


ALTER FUNCTION "public"."rpc_chart_active_businesses"("p_days" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_business_growth"("p_interval" "text" DEFAULT 'month'::"text") RETURNS TABLE("period" "date", "businesses_created" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    date_trunc(p_interval, b.created_at)::date as period,
    count(*) as businesses_created
  from business b
  group by 1
  order by 1;
$$;


ALTER FUNCTION "public"."rpc_chart_business_growth"("p_interval" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_daily_usage"("p_days" integer DEFAULT 30) RETURNS TABLE("day" "date", "sales_count" integer, "stores_active" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    d::date as day,
    count(sa.id) as sales_count,
    count(distinct sa.store_id) as stores_active
  from generate_series(
    now() - (p_days || ' days')::interval,
    now(),
    interval '1 day'
  ) d
  left join sales sa
    on date(sa.created_at) = d::date
   and sa.status = 'completed'
  group by d
  order by d;
$$;


ALTER FUNCTION "public"."rpc_chart_daily_usage"("p_days" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_inactive_businesses"("p_days" integer DEFAULT 30) RETURNS TABLE("status" "text", "businesses_count" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    case
      when max(sa.created_at) >= now() - (p_days || ' days')::interval
        then 'active'
      else 'inactive'
    end as status,
    count(*) as businesses_count
  from business b
  left join sales sa on sa.business_id = b.id
  group by status;
$$;


ALTER FUNCTION "public"."rpc_chart_inactive_businesses"("p_days" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_plan_distribution"() RETURNS TABLE("plan_id" "uuid", "businesses_count" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    sub.plan_id,
    count(*) as businesses_count
  from subscriptions sub
  group by sub.plan_id;
$$;


ALTER FUNCTION "public"."rpc_chart_plan_distribution"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_revenue_growth"("p_interval" "text" DEFAULT 'month'::"text") RETURNS TABLE("period" "date", "revenue" numeric, "sales_count" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    date_trunc(p_interval, sa.created_at)::date as period,
    coalesce(sum(sa.grand_total), 0) as revenue,
    count(*) as sales_count
  from sales sa
  where sa.status = 'completed'
  group by 1
  order by 1;
$$;


ALTER FUNCTION "public"."rpc_chart_revenue_growth"("p_interval" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_store_activity"() RETURNS TABLE("is_active" boolean, "stores_count" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    s.is_active,
    count(*) as stores_count
  from stores s
  group by s.is_active;
$$;


ALTER FUNCTION "public"."rpc_chart_store_activity"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_chart_time_to_first_sale"() RETURNS TABLE("bucket" "text", "businesses_count" integer)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  with first_sales as (
    select
      b.id as business_id,
      b.created_at as business_created_at,
      min(sa.created_at) as first_sale_at
    from business b
    left join sales sa
      on sa.business_id = b.id
     and sa.status = 'completed'
    group by b.id
  ),
  diffs as (
    select
      business_id,
      case
        when first_sale_at is null then 'never'
        when first_sale_at <= business_created_at + interval '1 day' then '0–1 days'
        when first_sale_at <= business_created_at + interval '3 days' then '2–3 days'
        when first_sale_at <= business_created_at + interval '7 days' then '4–7 days'
        when first_sale_at <= business_created_at + interval '14 days' then '8–14 days'
        else '15+ days'
      end as bucket
    from first_sales
  )
  select
    bucket,
    count(*) as businesses_count
  from diffs
  group by bucket
  order by
    case bucket
      when '0–1 days' then 1
      when '2–3 days' then 2
      when '4–7 days' then 3
      when '8–14 days' then 4
      when '15+ days' then 5
      else 6
    end;
$$;


ALTER FUNCTION "public"."rpc_chart_time_to_first_sale"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_employees_first_sale"() RETURNS TABLE("employee_id" "uuid", "employee_name" "text", "employee_email" "text", "employee_role" "text", "store_id" "uuid", "store_name" "text", "has_sale" boolean, "first_sale_id" "uuid", "first_sale_at" timestamp with time zone)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  with employee_sales as (
    select
      e.id as employee_id,
      e.full_name as employee_name,
      e.email as employee_email,
      e.role as employee_role,
      s.id as store_id,
      s.name as store_name,
      min(sa.created_at) as first_sale_at
    from employees e
    join stores s
      on s.id = e.store_id
    left join sales sa
      on sa.employee_id = e.id
     and sa.status = 'completed'
    group by
      e.id,
      e.full_name,
      e.email,
      e.role,
      s.id,
      s.name
  )
  select
    es.employee_id,
    es.employee_name,
    es.employee_email,
    es.employee_role,
    es.store_id,
    es.store_name,
    (es.first_sale_at is not null) as has_sale,
    sa.id as first_sale_id,
    es.first_sale_at
  from employee_sales es
  left join sales sa
    on sa.employee_id = es.employee_id
   and sa.created_at = es.first_sale_at
   and sa.status = 'completed';
$$;


ALTER FUNCTION "public"."rpc_employees_first_sale"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rpc_store_full_stats"() RETURNS TABLE("store_id" "uuid", "business_id" "uuid", "store_name" "text", "address" "text", "phone" "text", "country" "text", "city" "text", "currency_code" "text", "is_active" boolean, "created_at" timestamp with time zone, "employees_count" integer, "active_employees_count" integer, "categories_count" integer, "products_count" integer, "active_products_count" integer, "stock_units" numeric, "stock_products" integer, "last_stock_movement" timestamp with time zone, "cash_registers_count" integer, "open_sessions_count" integer, "last_cash_session" timestamp with time zone, "sales_count" integer, "total_sales" numeric, "last_sale_at" timestamp with time zone)
    LANGUAGE "sql" SECURITY DEFINER
    AS $$
  select
    s.id as store_id,
    s.business_id,

    s.name,
    s.address,
    s.phone,
    s.country,
    s.city,
    s.currency_code,
    s.is_active,
    s.created_at,

    count(distinct e.id) as employees_count,
    count(distinct e.id) filter (where e.is_active) as active_employees_count,

    count(distinct c.id) as categories_count,

    count(distinct p.id) as products_count,
    count(distinct p.id) filter (where p.status = 'active') as active_products_count,

    coalesce(sum(si.on_hand), 0) as stock_units,
    count(distinct si.product_id) as stock_products,
    max(sm.created_at) as last_stock_movement,

    count(distinct cr.id) as cash_registers_count,
    count(distinct cs.id) filter (where cs.status = 'open') as open_sessions_count,
    max(cs.updated_at) as last_cash_session,

    count(distinct sa.id) as sales_count,
    coalesce(sum(sa.grand_total), 0) as total_sales,
    max(sa.created_at) as last_sale_at

  from stores s

  left join employees e on e.store_id = s.id
  left join categories c on c.store_id = s.id
  left join products p on p.store_id = s.id
  left join stock_items si on si.store_id = s.id
  left join stock_movements sm on sm.store_id = s.id
  left join cash_registers cr on cr.store_id = s.id
  left join cash_sessions cs on cs.store_id = s.id
  left join sales sa
    on sa.store_id = s.id
   and sa.status = 'completed'

  group by s.id;
$$;


ALTER FUNCTION "public"."rpc_store_full_stats"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."search_products"("p_store_id" "uuid", "p_query" "text") RETURNS SETOF "public"."products"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_q text := trim(coalesce(p_query, ''));
begin
  set local row_security = off;

  v_self := app.current_employee_in_store(p_store_id);

  select * into v_store from stores where id = p_store_id limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  if v_self.role = 'admin' and not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_q = '' then
    -- Si no hay término de búsqueda, devolver los primeros 50 productos activos
    return query
      select * from products
      where store_id = p_store_id
        and (v_self.role = 'owner' or status = 'active')
      order by created_at desc
      limit 50;
  else
    -- Búsqueda flexible: nombre, SKU o barcode
    return query
      select * from products
      where store_id = p_store_id
        and (v_self.role = 'owner' or status = 'active')
        and (
          lower(name) like lower('%' || v_q || '%')
          or lower(coalesce(sku, '')) like lower('%' || v_q || '%')
          or lower(coalesce(barcode, '')) like lower('%' || v_q || '%')
        )
      order by created_at desc
      limit 100;
  end if;
end;
$$;


ALTER FUNCTION "public"."search_products"("p_store_id" "uuid", "p_query" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."search_products"("p_store_id" "uuid", "p_term" "text", "p_mode" "text" DEFAULT 'search'::"text") RETURNS TABLE("id" "uuid", "name" "text", "sku" "text", "price" numeric, "secondary_price" numeric, "tertiary_price" numeric, "cost_price" numeric, "tax" numeric, "barcode" "text", "image_url" "text", "category" "text", "on_hand" numeric, "has_expiration" boolean, "has_expired_stock" boolean)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_plan json;
  v_max_products int;
begin
  -- 🧠 Plan
  v_plan := get_current_plan(p_store_id);
  v_max_products := coalesce((v_plan->>'max_products')::int, 100);

  return query
  with base_products as (
    select
      p.id,
      p.name,
      p.sku,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.barcode,
      p.image_url,
      p.has_expiration,
      c.name as category
    from products p
    left join categories c on c.id = p.category_id
    where p.store_id = p_store_id
      and p.status = 'active'
      and (
        (p_mode = 'scan' and p.barcode = trim(p_term))
        or
        (p_mode <> 'scan' and (
          p.name ilike '%' || trim(p_term) || '%'
          or p.sku ilike '%' || trim(p_term) || '%'
          or p.barcode ilike '%' || trim(p_term) || '%'
        ))
      )
    order by p.created_at asc
    limit v_max_products
  ),
  stock_calc as (
    select
      bp.id as product_id,

      -- 🧮 Stock usable real
      case
        when bp.has_expiration then (
          select coalesce(sum(b.quantity), 0)
          from product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.expiration_date::date >= current_date
        )
        else coalesce(si.on_hand, 0)
      end as on_hand,

      -- ⚠️ Tiene stock vencido
      case
        when bp.has_expiration then exists (
          select 1
          from product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.expiration_date::date < current_date
            and b.quantity > 0
        )
        else false
      end as has_expired_stock

    from base_products bp
    left join stock_items si
      on si.product_id = bp.id
     and si.store_id = p_store_id
  )
  select
    bp.id,
    bp.name,
    bp.sku,
    bp.price,
    bp.secondary_price,
    bp.tertiary_price,
    bp.cost_price,
    bp.tax,
    bp.barcode,
    bp.image_url,
    bp.category,
    sc.on_hand,
    bp.has_expiration,
    sc.has_expired_stock
  from base_products bp
  join stock_calc sc on sc.product_id = bp.id
  order by bp.name;
end;
$$;


ALTER FUNCTION "public"."search_products"("p_store_id" "uuid", "p_term" "text", "p_mode" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_product_image"("p_product_id" "uuid", "p_image_url" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_product products;
  v_store stores;
  v_business business;
  v_employee employees;
begin
  -- 🔐 Auth
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  -- 📦 Producto
  select * into v_product
  from products
  where id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  -- 🏬 Tienda
  select * into v_store
  from stores
  where id = v_product.store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👑 Owner
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  -- 👷 Empleado
  if v_business.id is null then
    select * into v_employee
    from employees e
    where e.auth_user_id = v_uid
      and e.store_id = v_store.id
      and e.is_active = true
    limit 1;

    if not found then
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;

    if v_employee.role not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
    end if;
  end if;

  -- 🖼️ Update imagen
  update products
  set
    image_url = p_image_url,
    updated_at = now()
  where id = p_product_id;

end;
$$;


ALTER FUNCTION "public"."set_product_image"("p_product_id" "uuid", "p_image_url" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_store_logo"("p_store_id" "uuid", "p_logo_url" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'app', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_store stores;
  v_business business;
  v_employee employees;
begin
  -- 🔐 Auth
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  -- 🏬 Store
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  -- 👑 Owner del business
  select * into v_business
  from business b
  where b.id = v_store.business_id
    and b.auth_user_id = v_uid
  limit 1;

  -- 👷 Empleado
  if v_business.id is null then
    select * into v_employee
    from employees e
    where e.auth_user_id = v_uid
      and e.store_id = v_store.id
      and e.is_active = true
    limit 1;

    if not found then
      raise exception 'ACCESS_DENIED_NOT_IN_STORE';
    end if;

    if v_employee.role not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
    end if;
  end if;

  -- 🖼️ Update logo
  update stores
  set
    logo_url = p_logo_url,
    updated_at = now()
  where id = p_store_id;

end;
$$;


ALTER FUNCTION "public"."set_store_logo"("p_store_id" "uuid", "p_logo_url" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_subscription_status"("p_provider_subscription_id" "text", "p_status" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  update subscriptions
  set status = p_status,
      updated_at = now()
  where provider_subscription_id = p_provider_subscription_id;

  if not found then
    raise notice '⚠️ No se encontró subscription_id % para actualizar.', p_provider_subscription_id;
  end if;
end;
$$;


ALTER FUNCTION "public"."set_subscription_status"("p_provider_subscription_id" "text", "p_status" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  new.updated_at = now();
  return new;
end;
$$;


ALTER FUNCTION "public"."set_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."start_free_trial"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_business_id uuid;
  v_sub subscriptions;
  v_current_plan_name text;
  v_pro_plan record;
begin
  if v_uid is null then
    raise exception 'NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  select b.id into v_business_id from business b where b.auth_user_id = v_uid limit 1;

  if v_business_id is null then
    raise exception 'BUSINESS_NOT_FOUND';
  end if;

  select * into v_sub from subscriptions where business_id = v_business_id limit 1;

  if not found then
    raise exception 'SUBSCRIPTION_NOT_FOUND';
  end if;

  if v_sub.plan_id is null then
    v_current_plan_name := 'Free';
  else
    select p.name into v_current_plan_name from plans p where p.id = v_sub.plan_id limit 1;
    if v_current_plan_name is null then
      raise exception 'PLAN_REF_NOT_FOUND';
    end if;
    if lower(v_current_plan_name) <> 'free' then
      raise exception 'Solo el plan Free puede iniciar trial';
    end if;
  end if;

  if v_sub.trial_start is not null or v_sub.trial_end is not null then
    raise exception 'Ya usó un periodo de prueba.';
  end if;

  select * into v_pro_plan from plans where lower(name) = 'pro' limit 1;
  if not found then
    raise exception 'PLAN_PRO_NOT_FOUND';
  end if;

  update subscriptions
  set
    provider = 'internal',
    plan_id = v_pro_plan.id,
    provider_product_id = v_pro_plan.stripe_product_id,
    provider_price_id = v_pro_plan.stripe_price_id,
    status = 'trialing',
    trial_start = now(),
    trial_end = now() + interval '7 days',
    current_period_start = now(),
    current_period_end = now() + interval '7 days',
    updated_at = now()
  where id = v_sub.id;

  raise notice 'Trial Pro activado para el negocio % hasta %', v_business_id, now() + interval '7 days';
end;
$$;


ALTER FUNCTION "public"."start_free_trial"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."toggle_cash_register_status"("p_cash_register_id" "uuid", "p_active" boolean) RETURNS "public"."cash_registers"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_register cash_registers;
  v_plan json;
  v_max_registers int;
  v_total_registers int;
begin
  set local row_security = off;

  -- 🔍 Caja objetivo
  select * into v_register
  from cash_registers
  where id = p_cash_register_id
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  -- 🏬 Tienda asociada
  select * into v_store
  from stores
  where id = v_register.store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- 👤 Empleado actual
  v_self := app.current_employee_in_store(v_store.id);

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_NOT_ALLOWED';
  end if;

  if v_self.role = 'admin' and not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 💳 Obtener plan y límite por tienda
  v_plan := get_current_plan(v_store.id);
  v_max_registers := (v_plan->>'max_cash_registers')::int;

  if v_max_registers is null or v_max_registers <= 0 then
    v_max_registers := 1;
  end if;

  -- 🚫 Validar límite si intenta activar
  if p_active = true then
    select count(*) into v_total_registers
    from cash_registers cr
    where cr.store_id = v_store.id
      and cr.is_active = true;

    if v_total_registers >= v_max_registers then
      raise exception 'PLAN_LIMIT_REACHED';
    end if;
  end if;

  -- ✅ Actualizar estado
  update cash_registers
  set is_active = p_active,
      updated_at = now()
  where id = p_cash_register_id
  returning * into v_register;

  raise notice '💵 Caja % actualizada a estado: %', v_register.name, p_active;

  return v_register;
end;
$$;


ALTER FUNCTION "public"."toggle_cash_register_status"("p_cash_register_id" "uuid", "p_active" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."toggle_employee_status"("p_employee_id" "uuid") RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_target employees;
  v_new_status boolean;
  v_plan json;
  v_max_employees int;
  v_total int;
begin
  set local row_security = off;

  -- 🔍 Empleado objetivo
  select * into v_target
  from employees
  where id = p_employee_id
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  -- 👤 Empleado actual (quien ejecuta la acción)
  v_self := app.current_employee_in_store(v_target.store_id);

  if v_self.role <> 'owner' then
    raise exception 'ACCESS_NOT_OWNER';
  end if;

  if v_target.role = 'owner' then
    raise exception 'EMPLOYEE_CANNOT_DEACTIVATE_OWNER';
  end if;

  -- 💳 Obtener plan actual de la tienda (no del negocio)
  v_plan := get_current_plan(v_target.store_id);
  v_max_employees := (v_plan->>'max_employees')::int;

  if v_max_employees is null or v_max_employees <= 0 then
    v_max_employees := 1;
  end if;

  -- 🧩 Determinar nuevo estado
  v_new_status := not v_target.is_active;

  -- 🚫 Si intenta activar y ya alcanzó el límite en esta tienda
  if v_new_status = true then
    select count(*) into v_total
    from employees e
    where e.store_id = v_target.store_id
      and e.is_active = true;

    if v_total >= v_max_employees then
      raise exception 'PLAN_LIMIT_REACHED';
    end if;
  end if;

  -- ✅ Actualizar estado
  update employees
  set is_active = v_new_status,
      updated_at = now()
  where id = p_employee_id;

  -- 📦 Retornar respuesta JSON
  return json_build_object(
    'employee_id', v_target.id,
    'full_name', v_target.full_name,
    'new_status', case when v_new_status then 'active' else 'inactive' end,
    'message', case
      when v_new_status then 'EMPLOYEE_REACTIVATED'
      else 'EMPLOYEE_DEACTIVATED'
    end
  );
end;
$$;


ALTER FUNCTION "public"."toggle_employee_status"("p_employee_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."toggle_product_status"("p_product_id" "uuid", "p_active" boolean) RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_prod products;
  v_store stores;
  v_self employees;
  v_new_status product_status;
begin
  set local row_security = off;

  select * into v_prod from products where id = p_product_id;
  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  select * into v_store from stores where id = v_prod.store_id;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  v_self := app.current_employee_in_store(v_store.id);

  if v_self.role = 'owner' or (v_self.role = 'admin' and v_self.is_active) then
    v_new_status := case when p_active then 'active' else 'inactive' end;

    update products
    set status = v_new_status,
        updated_at = now()
    where id = p_product_id;

    return json_build_object(
      'product_id', p_product_id,
      'new_status', v_new_status,
      'updated_at', now()
    );
  else
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;
end;
$$;


ALTER FUNCTION "public"."toggle_product_status"("p_product_id" "uuid", "p_active" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."toggle_store_active"("p_store_id" "uuid", "p_active" boolean) RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_store stores;
  v_business_id uuid;
  v_updated stores;
  v_plan json;
  v_max_stores int;
  v_total_active int;
begin
  set local row_security = off;

  -- 🧩 Obtener la tienda
  select * into v_store
  from stores
  where id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_business_id := v_store.business_id;

  -- 👤 Validar que el usuario sea owner del negocio
  v_self := app.current_employee_in_store(p_store_id);

  if v_self.role <> 'owner' then
    raise exception 'ONLY_OWNER_CAN_TOGGLE_STORE';
  end if;

  -- 🚫 Si ya está en el mismo estado → lanzar error informativo
  if v_store.is_active = p_active then
    if p_active then
      raise exception 'STORE_ALREADY_ACTIVE';
    else
      raise exception 'STORE_ALREADY_INACTIVE';
    end if;
  end if;

  -- ✅ Solo validar límite si se intenta ACTIVAR
  if p_active = true then
    -- 💳 Obtener plan actual del negocio
    v_plan := get_current_plan_for_business(v_business_id);
    v_max_stores := coalesce((v_plan->>'max_stores')::int, 1);

    -- 📊 Contar tiendas activas
    select count(*) into v_total_active
    from stores
    where business_id = v_business_id
      and is_active = true;

    -- 🚫 Si ya alcanzó el límite, no permitir activar
    if v_total_active >= v_max_stores then
      raise exception 'PLAN_LIMIT_REACHED';
    end if;
  end if;

  -- ⚙️ Actualizar estado
  update stores
  set is_active = p_active,
      updated_at = now()
  where id = p_store_id
  returning * into v_updated;

  -- 📦 Retornar respuesta
  return json_build_object(
    'id', v_updated.id,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at,
    'message', case
      when p_active then 'STORE_ACTIVATED'
      else 'STORE_DEACTIVATED'
    end
  );
end;
$$;


ALTER FUNCTION "public"."toggle_store_active"("p_store_id" "uuid", "p_active" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_employee_data"("p_employee_id" "uuid", "p_full_name" "text", "p_phone" "text", "p_second_phone" "text", "p_requieres_pin" boolean) RETURNS "json"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_target employees;
  v_updated employees;
begin
  set local row_security = off;

  select * into v_target
  from employees
  where id = p_employee_id
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  v_self := app.current_employee_in_store(v_target.store_id);

  if v_self.role <> 'owner' and v_self.id <> v_target.id then
    raise exception 'ACCESS_NOT_ALLOWED';
  end if;

  if v_target.role = 'owner' and v_self.id <> v_target.id then
    raise exception 'ACTION_CANNOT_EDIT_OWNER';
  end if;

  update employees
  set 
    full_name = coalesce(p_full_name, full_name),
    phone_number = coalesce(p_phone, phone_number),
    second_phone_number = coalesce(p_second_phone, second_phone_number),
    requieres_pin_cash_register = coalesce(p_requieres_pin, requieres_pin_cash_register),
    updated_at = now()
  where id = p_employee_id
  returning * into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'full_name', v_updated.full_name,
    'phone_number', v_updated.phone_number,
    'second_phone_number', v_updated.second_phone_number,
    'requieres_pin_cash_register', v_updated.requieres_pin_cash_register,
    'updated_at', v_updated.updated_at
  );
end;
$$;


ALTER FUNCTION "public"."update_employee_data"("p_employee_id" "uuid", "p_full_name" "text", "p_phone" "text", "p_second_phone" "text", "p_requieres_pin" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_self employees;
  v_target employees;
begin
  set local row_security = off;

  select * into v_target
  from employees
  where id = p_employee_id;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  v_self := app.current_employee_in_store(v_target.store_id);

  if v_self.role <> 'owner' then
    raise exception 'ACCESS_NOT_OWNER';
  end if;

  if v_self.id = v_target.id then
    raise exception 'ACTION_OWNER_CANNOT_CHANGE_OWN_ROLE';
  end if;

  update employees
  set role = p_role,
      updated_at = now()
  where id = p_employee_id;
end;
$$;


ALTER FUNCTION "public"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_product_info"("p_product_id" "uuid", "p_name" "text" DEFAULT NULL::"text", "p_sku" "text" DEFAULT NULL::"text", "p_category_id" "uuid" DEFAULT NULL::"uuid", "p_price" numeric DEFAULT NULL::numeric, "p_cost_price" numeric DEFAULT NULL::numeric, "p_barcode" "text" DEFAULT NULL::"text", "p_tax" numeric DEFAULT NULL::numeric) RETURNS TABLE("id" "uuid", "name" "text", "sku" "text", "category_id" "uuid", "price" numeric, "cost_price" numeric, "barcode" "text", "tax" numeric, "status" "public"."product_status", "updated_at" timestamp with time zone)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_prod products;
  v_store stores;
  v_self employees;
begin
  set local row_security = off;

  -- Validar producto
  select * into v_prod from products where id = p_product_id;
  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  -- Validar tienda
  select * into v_store from stores where id = v_prod.store_id;
  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if not v_store.is_active then
    raise exception 'STORE_INACTIVE';
  end if;

  -- Validar permisos
  v_self := app.current_employee_in_store(v_store.id);
  if v_self.role not in ('owner', 'admin') or not v_self.is_active then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  -- Actualizar producto y devolver fila
  return query
  update products
  set
    name = coalesce(p_name, name),
    sku = coalesce(p_sku, sku),
    category_id = coalesce(p_category_id, category_id),
    price = coalesce(p_price, price),
    cost_price = coalesce(p_cost_price, cost_price),
    barcode = coalesce(p_barcode, barcode),
    tax = coalesce(p_tax, tax),
    updated_at = now()
  where id = p_product_id
  returning
    id, name, sku, category_id, price, cost_price, barcode, tax, status, updated_at;
end;
$$;


ALTER FUNCTION "public"."update_product_info"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_sale_status_secure"("p_store_id" "uuid", "p_sale_id" "uuid", "p_new_status" "public"."sale_status", "p_cash_register_id" "uuid", "p_pin" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_emp employees;
  v_sale sales;
  v_register cash_registers;
begin
  -- Obtener empleado autenticado en la tienda
  v_emp := app.current_employee_in_store(p_store_id);

  -- Verificar rol permitido
  if v_emp.role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_ROLE';
  end if;

  -- Obtener la venta
  select * into v_sale
  from sales s
  where s.id = p_sale_id
    and s.store_id = p_store_id;

  if not found then
    raise exception 'SALE_NOT_FOUND';
  end if;

  -- Validar que no esté ya en el nuevo estado
  if v_sale.status = p_new_status then
    raise exception 'SALE_STATUS_ALREADY_SET';
  end if;

  -- Validar la caja registradora
  select * into v_register
  from cash_registers cr
  where cr.id = p_cash_register_id
    and cr.store_id = p_store_id;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  -- Validar PIN si se requiere
  if v_emp.requieres_pin_cash_register then
    if p_pin is null or length(trim(p_pin)) = 0 then
      raise exception 'PIN_REQUIRED';
    end if;

    if v_register.pin_hash is null then
      raise exception 'CASH_REGISTER_NO_PIN';
    end if;

    -- Validar el PIN usando crypt
    if not (crypt(p_pin, v_register.pin_hash) = v_register.pin_hash) then
      raise exception 'PIN_INVALID';
    end if;
  end if;

  -- Actualizar el estado de la venta
  update sales
  set status = p_new_status,
      updated_at = now()
  where id = p_sale_id;

end;
$$;


ALTER FUNCTION "public"."update_sale_status_secure"("p_store_id" "uuid", "p_sale_id" "uuid", "p_new_status" "public"."sale_status", "p_cash_register_id" "uuid", "p_pin" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_subscription_status"("p_provider_subscription_id" "text", "p_status" "text" DEFAULT 'canceled'::"text", "p_plan_id" "uuid" DEFAULT NULL::"uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
begin
  update subscriptions
  set 
    status = p_status,
    plan_id = p_plan_id,
    canceled_at = case when p_status = 'canceled' then now() else canceled_at end,
    updated_at = now()
  where provider_subscription_id = p_provider_subscription_id;
end;
$$;


ALTER FUNCTION "public"."update_subscription_status"("p_provider_subscription_id" "text", "p_status" "text", "p_plan_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."upsert_stripe_subscription"("p_provider" "text", "p_provider_customer_id" "text", "p_status" "text", "p_business_id" "uuid" DEFAULT NULL::"uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'extensions', 'pg_temp'
    AS $$
declare
  v_business_id uuid;
  v_subscription_id uuid;
begin
  -- 1️⃣ Determinar el negocio asociado
  if p_business_id is not null then
    v_business_id := p_business_id;
  else
    select b.id
    into v_business_id
    from business b
    where b.auth_user_id = auth.uid()
    limit 1;

    if v_business_id is null then
      raise exception 'No se encontró un negocio asociado al usuario actual.';
    end if;
  end if;

  -- 2️⃣ Hacer UPSERT de la suscripción
  insert into subscriptions (
    business_id,
    provider,
    provider_customer_id,
    status,
    created_at,
    updated_at
  )
  values (
    v_business_id,
    p_provider,
    p_provider_customer_id,
    p_status,
    now(),
    now()
  )
  on conflict (business_id) do update
    set provider_customer_id = excluded.provider_customer_id,
        provider = excluded.provider,
        status = excluded.status,
        updated_at = now()
  returning id into v_subscription_id;

  -- 3️⃣ Retornar el id de la suscripción
  return v_subscription_id;
end;
$$;


ALTER FUNCTION "public"."upsert_stripe_subscription"("p_provider" "text", "p_provider_customer_id" "text", "p_status" "text", "p_business_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."upsert_subscription_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_provider_customer_id" "text", "p_provider_subscription_id" "text", "p_provider_price_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text", "p_cancel_at_period_end" boolean, "p_cancel_at" timestamp with time zone, "p_canceled_at" timestamp with time zone) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'pg_temp'
    AS $$
declare
  v_env text := lower(coalesce(p_environment,'live'));
  v_new_status text := lower(coalesce(p_status,'active'));
  v_new_tier_id uuid;
  v_id uuid;
begin
  set local row_security = off;

  if v_env not in ('test','live') then raise exception 'ERROR_INVALID_ENVIRONMENT'; end if;
  if p_account_id is null then raise exception 'ERROR_MISSING_ACCOUNT_ID'; end if;
  if coalesce(p_provider_subscription_id,'') = '' then raise exception 'ERROR_MISSING_SUBSCRIPTION_ID'; end if;
  if coalesce(p_provider_price_id,'') = '' then raise exception 'ERROR_MISSING_PRICE_ID'; end if;

  v_new_tier_id := public._resolve_billing_tier_by_price(v_env, p_provider_price_id);

  insert into public.account_subscriptions as s (
    account_id, environment, provider,
    billing_tier_id,
    provider_customer_id, provider_subscription_id,
    currency, status,
    trial_start, trial_end,
    current_period_start, current_period_end,
    cancel_at_period_end, cancel_at, canceled_at,
    trial_used
  )
  values (
    p_account_id, v_env, 'stripe',
    v_new_tier_id,
    p_provider_customer_id, p_provider_subscription_id,
    p_currency, v_new_status,
    p_trial_start, p_trial_end,
    p_current_period_start, p_current_period_end,
    coalesce(p_cancel_at_period_end,false), p_cancel_at, p_canceled_at,
    (p_trial_end is not null)
  )
  on conflict (account_id, environment) do update
  set
    previous_billing_tier_id = case when s.billing_tier_id is distinct from excluded.billing_tier_id then s.billing_tier_id else s.previous_billing_tier_id end,
    previous_status          = case when s.status is distinct from excluded.status then s.status else s.previous_status end,
    previous_period_end      = case when s.current_period_end is distinct from excluded.current_period_end then s.current_period_end else s.previous_period_end end,
    previous_changed_at      = case
      when (s.billing_tier_id is distinct from excluded.billing_tier_id)
        or (s.status is distinct from excluded.status)
        or (s.current_period_end is distinct from excluded.current_period_end)
      then now() else s.previous_changed_at end,

    billing_tier_id          = excluded.billing_tier_id,
    provider_customer_id     = excluded.provider_customer_id,
    provider_subscription_id = excluded.provider_subscription_id,
    currency                 = excluded.currency,
    status                   = excluded.status,
    trial_start              = excluded.trial_start,
    trial_end                = excluded.trial_end,
    trial_used               = (s.trial_used or excluded.trial_used),
    current_period_start     = excluded.current_period_start,
    current_period_end       = excluded.current_period_end,
    cancel_at_period_end     = excluded.cancel_at_period_end,
    cancel_at                = excluded.cancel_at,
    canceled_at              = excluded.canceled_at,
    updated_at               = now()
  returning s.id into v_id;

  return jsonb_build_object('ok', true, 'subscription_id', v_id);
end;
$$;


ALTER FUNCTION "public"."upsert_subscription_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_provider_customer_id" "text", "p_provider_subscription_id" "text", "p_provider_price_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text", "p_cancel_at_period_end" boolean, "p_cancel_at" timestamp with time zone, "p_canceled_at" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."upsert_subscription_stripe"("p_current_period_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_plan_id" "uuid", "p_provider" "text", "p_provider_customer_id" "text", "p_provider_price_id" "text", "p_provider_product_id" "text", "p_provider_subscription_id" "text", "p_provider_subscription_item_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_trial_end" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_canceled_at" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_business_id" "uuid" DEFAULT NULL::"uuid") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_subscription_id uuid;
begin
  if p_business_id is null then
    raise exception '❌ Se requiere business_id para crear la suscripción.';
  end if;

  select id
  into v_subscription_id
  from subscriptions
  where business_id = p_business_id
  limit 1;

  if found then
    update subscriptions
    set
      provider_subscription_id = p_provider_subscription_id,
      provider_subscription_item_id = p_provider_subscription_item_id,
      provider_price_id = p_provider_price_id,
      provider_product_id = p_provider_product_id,
      status = p_status,
      trial_start = coalesce(p_trial_start, subscriptions.trial_start),
      trial_end   = coalesce(p_trial_end, subscriptions.trial_end),
      current_period_start = p_current_period_start,
      current_period_end   = p_current_period_end,
      canceled_at          = p_canceled_at,
      plan_id              = p_plan_id,
      updated_at           = now()
    where business_id = p_business_id
    returning id into v_subscription_id;

    raise notice '🔄 Suscripción actualizada: business_id=%, status=%',
      p_business_id, p_status;
  else
    insert into subscriptions (
      business_id,
      provider,
      provider_customer_id,
      provider_subscription_id,
      provider_subscription_item_id,
      provider_price_id,
      provider_product_id,
      status,
      trial_start,
      trial_end,
      current_period_start,
      current_period_end,
      canceled_at,
      plan_id,
      created_at
    )
    values (
      p_business_id,
      p_provider,
      p_provider_customer_id,
      p_provider_subscription_id,
      p_provider_subscription_item_id,
      p_provider_price_id,
      p_provider_product_id,
      p_status,
      p_trial_start,
      p_trial_end,
      p_current_period_start,
      p_current_period_end,
      p_canceled_at,
      p_plan_id,
      now()
    )
    returning id into v_subscription_id;

    raise notice '🆕 Nueva suscripción creada: business_id=%, status=%',
      p_business_id, p_status;
  end if;

  return v_subscription_id;
end;
$$;


ALTER FUNCTION "public"."upsert_subscription_stripe"("p_current_period_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_plan_id" "uuid", "p_provider" "text", "p_provider_customer_id" "text", "p_provider_price_id" "text", "p_provider_product_id" "text", "p_provider_subscription_id" "text", "p_provider_subscription_item_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_canceled_at" timestamp with time zone, "p_business_id" "uuid") OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."account_subscriptions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "account_id" "uuid" NOT NULL,
    "billing_tier_id" "uuid" NOT NULL,
    "previous_billing_tier_id" "uuid",
    "previous_status" "text",
    "previous_period_end" timestamp with time zone,
    "previous_changed_at" timestamp with time zone,
    "provider" "text" DEFAULT 'stripe'::"text" NOT NULL,
    "environment" "text" NOT NULL,
    "provider_customer_id" "text",
    "provider_subscription_id" "text",
    "currency" "text",
    "status" "text" NOT NULL,
    "trial_start" timestamp with time zone,
    "trial_end" timestamp with time zone,
    "trial_used" boolean DEFAULT false NOT NULL,
    "current_period_start" timestamp with time zone,
    "current_period_end" timestamp with time zone,
    "cancel_at_period_end" boolean DEFAULT false NOT NULL,
    "cancel_at" timestamp with time zone,
    "canceled_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "account_subscriptions_environment_check" CHECK (("environment" = ANY (ARRAY['test'::"text", 'live'::"text"]))),
    CONSTRAINT "account_subscriptions_provider_check" CHECK (("provider" = 'stripe'::"text")),
    CONSTRAINT "account_subscriptions_status_check" CHECK (("status" = ANY (ARRAY['starter'::"text", 'trialing'::"text", 'active'::"text", 'past_due'::"text", 'canceled'::"text"])))
);


ALTER TABLE "public"."account_subscriptions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."billing_tiers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "code" "text" NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "billing_interval" "text" DEFAULT 'year'::"text" NOT NULL,
    "entitlements" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "pricing_matrix" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "stripe_config" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "is_contact_sales" boolean DEFAULT false NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "billing_tiers_billing_interval_check" CHECK (("billing_interval" = 'year'::"text")),
    CONSTRAINT "billing_tiers_code_check" CHECK (("code" = ANY (ARRAY['starter'::"text", 'business'::"text", 'enterprise'::"text"]))),
    CONSTRAINT "billing_tiers_entitlements_shape_chk" CHECK ((("jsonb_typeof"("entitlements") = 'object'::"text") AND ((("entitlements" ? 'limits'::"text") = false) OR ("jsonb_typeof"(("entitlements" -> 'limits'::"text")) = 'object'::"text")) AND ((("entitlements" ? 'features'::"text") = false) OR ("jsonb_typeof"(("entitlements" -> 'features'::"text")) = 'object'::"text")))),
    CONSTRAINT "billing_tiers_pricing_matrix_shape_chk" CHECK (("jsonb_typeof"("pricing_matrix") = 'object'::"text")),
    CONSTRAINT "billing_tiers_stripe_config_shape_chk" CHECK (("jsonb_typeof"("stripe_config") = 'object'::"text"))
);


ALTER TABLE "public"."billing_tiers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."business" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "auth_user_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."business" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."cash_sessions" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "cash_register_id" "uuid" NOT NULL,
    "opened_by_employee_id" "uuid" NOT NULL,
    "closed_by_employee_id" "uuid",
    "opened_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "closed_at" timestamp with time zone,
    "opening_cash" numeric(12,2) DEFAULT 0 NOT NULL,
    "closing_cash" numeric(12,2),
    "status" "public"."cash_session_status" DEFAULT 'open'::"public"."cash_session_status" NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."cash_sessions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."categories" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."categories" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."page_view_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "device_id" "uuid" NOT NULL,
    "device_type" "text" NOT NULL,
    "pathname" "text" NOT NULL,
    "referrer" "text",
    "visited_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "page_view_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"])))
);


ALTER TABLE "public"."page_view_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."plans" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "monthly_price" numeric DEFAULT 0 NOT NULL,
    "yearly_price" numeric,
    "stripe_product_id_prod" "text",
    "stripe_price_id_prod" "text",
    "stripe_yearly_price_id_prod" "text",
    "stripe_product_id_test" "text",
    "stripe_price_id_test" "text",
    "stripe_yearly_price_id_test" "text",
    "max_stores" integer,
    "max_cash_registers" integer,
    "max_employees" integer,
    "max_categories" integer,
    "max_products" integer,
    "max_stock_movements" integer,
    "max_sales_per_month" integer,
    "support_level" "text",
    "employee_photo" boolean DEFAULT false,
    "product_image" boolean DEFAULT false,
    "employee_cards" boolean DEFAULT false,
    "watermark_free_receipts" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."plans" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."product_batches" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "product_id" "uuid" NOT NULL,
    "store_id" "uuid" NOT NULL,
    "quantity" numeric(14,3) DEFAULT 0 NOT NULL,
    "expiration_date" timestamp with time zone NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "created_by" "uuid" NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."product_batches" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."sale_items" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "sale_id" "uuid" NOT NULL,
    "store_id" "uuid" NOT NULL,
    "product_id" "uuid",
    "employee_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "quantity" numeric(14,3) NOT NULL,
    "unit_price" numeric(14,2) NOT NULL,
    "discount_amount" numeric(14,2) DEFAULT 0 NOT NULL,
    "tax_amount" numeric(14,2) DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "sale_items_quantity_check" CHECK (("quantity" > (0)::numeric))
);


ALTER TABLE "public"."sale_items" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."sales" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "business_id" "uuid" NOT NULL,
    "store_id" "uuid" NOT NULL,
    "cash_register_id" "uuid" NOT NULL,
    "cash_session_id" "uuid" NOT NULL,
    "employee_id" "uuid" NOT NULL,
    "status" "public"."sale_status" DEFAULT 'draft'::"public"."sale_status" NOT NULL,
    "is_refund" boolean DEFAULT false NOT NULL,
    "subtotal" numeric(14,2) DEFAULT 0 NOT NULL,
    "discount_total" numeric(14,2) DEFAULT 0 NOT NULL,
    "tax_total" numeric(14,2) DEFAULT 0 NOT NULL,
    "grand_total" numeric(14,2) DEFAULT 0 NOT NULL,
    "currency_code" "text" DEFAULT 'USD'::"text" NOT NULL,
    "payment_method" "public"."payment_method",
    "payment_amount" numeric(14,2),
    "paid_at" timestamp with time zone,
    "receipt_format" "text",
    "email_recipient" "text",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "invoice_id" bigint,
    "sale_date" timestamp with time zone,
    "money_received" numeric(14,2),
    "is_offline" boolean DEFAULT false NOT NULL,
    "change_amount" numeric(14,2) DEFAULT 0,
    CONSTRAINT "sales_receipt_format_check" CHECK (("receipt_format" = ANY (ARRAY['ticket'::"text", 'pdf'::"text"])))
);


ALTER TABLE "public"."sales" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stock_items" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "product_id" "uuid" NOT NULL,
    "on_hand" numeric(14,3) DEFAULT 0 NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."stock_items" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stock_movements" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "store_id" "uuid" NOT NULL,
    "product_id" "uuid" NOT NULL,
    "date" timestamp with time zone DEFAULT "now"() NOT NULL,
    "type" "public"."movement_type" NOT NULL,
    "quantity" numeric(14,3) NOT NULL,
    "unit_cost" numeric(14,3),
    "reason" "text",
    "ref_table" "text",
    "ref_id" "uuid",
    "created_by" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "batch_id" "uuid"
);


ALTER TABLE "public"."stock_movements" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stores" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "business_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "address" "text",
    "phone" "text",
    "logo_url" "text",
    "country" "text" DEFAULT 'US'::"text",
    "city" "text",
    "currency_code" "text" DEFAULT 'USD'::"text" NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "store_type" "text" NOT NULL,
    "employee_count" "text",
    "uses_pos_system" boolean DEFAULT false,
    "previous_pos_name" "text"
);


ALTER TABLE "public"."stores" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscription_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "subscription_id" "uuid" NOT NULL,
    "provider" "text" DEFAULT 'stripe'::"text" NOT NULL,
    "environment" "text" NOT NULL,
    "provider_event_id" "text" NOT NULL,
    "provider_event_type" "text" NOT NULL,
    "old_status" "text",
    "new_status" "text",
    "old_billing_tier_id" "uuid",
    "new_billing_tier_id" "uuid",
    "payload" "jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "subscription_events_environment_check" CHECK (("environment" = ANY (ARRAY['test'::"text", 'live'::"text"]))),
    CONSTRAINT "subscription_events_provider_check" CHECK (("provider" = 'stripe'::"text"))
);


ALTER TABLE "public"."subscription_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscription_history" (
    "business_id" "uuid" NOT NULL,
    "provider_customer_id" "text",
    "old_plan_id" "uuid",
    "new_plan_id" "uuid",
    "change_type" "text" NOT NULL,
    "changed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "subscription_history_change_type_check" CHECK (("change_type" = ANY (ARRAY['upgrade'::"text", 'downgrade'::"text", 'cancel'::"text", 'trial_end'::"text", 'reactivation'::"text"])))
);


ALTER TABLE "public"."subscription_history" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscriptions" (
    "id" "uuid" DEFAULT "extensions"."uuid_generate_v4"() NOT NULL,
    "business_id" "uuid" NOT NULL,
    "provider" "text" NOT NULL,
    "provider_customer_id" "text",
    "provider_subscription_id" "text",
    "provider_subscription_item_id" "text",
    "provider_price_id" "text",
    "provider_product_id" "text",
    "status" "text" NOT NULL,
    "trial_start" timestamp with time zone,
    "trial_end" timestamp with time zone,
    "current_period_start" timestamp with time zone,
    "current_period_end" timestamp with time zone,
    "canceled_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "plan_id" "uuid",
    "last_plan_id" "uuid",
    "last_status" "text",
    "last_canceled_at" timestamp with time zone,
    "monthly_changes" integer DEFAULT 0 NOT NULL,
    "last_change_month" integer DEFAULT EXTRACT(month FROM "now"()) NOT NULL,
    "last_change_year" integer DEFAULT EXTRACT(year FROM "now"()) NOT NULL,
    "last_changed_at" timestamp with time zone,
    CONSTRAINT "subscriptions_status_check" CHECK (("status" = ANY (ARRAY['trialing'::"text", 'active'::"text", 'past_due'::"text", 'canceled'::"text", 'incomplete'::"text", 'incomplete_expired'::"text", 'unpaid'::"text", 'free'::"text"])))
);


ALTER TABLE "public"."subscriptions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_action_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "action" "text" NOT NULL,
    "device_type" "text" NOT NULL,
    "metadata" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "device_id" "uuid" NOT NULL,
    CONSTRAINT "user_action_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"])))
);


ALTER TABLE "public"."user_action_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_device_details" (
    "device_id" "uuid" NOT NULL,
    "user_id" "uuid",
    "device_type" "text" NOT NULL,
    "os" "text",
    "os_version" "text",
    "browser" "text",
    "browser_version" "text",
    "screen_width" integer,
    "screen_height" integer,
    "pixel_ratio" numeric,
    "cpu_cores" integer,
    "memory_gb" numeric,
    "language" "text",
    "timezone" "text",
    "dark_mode" boolean,
    "touch_support" boolean,
    "cookies_enabled" boolean,
    "online" boolean,
    "connection_effective" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "user_device_details_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"])))
);


ALTER TABLE "public"."user_device_details" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_device_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "event_type" "text" NOT NULL,
    "device_type" "text" NOT NULL,
    "os" "text",
    "browser" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "device_id" "uuid" NOT NULL,
    CONSTRAINT "user_device_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"]))),
    CONSTRAINT "user_device_logs_event_type_check" CHECK (("event_type" = ANY (ARRAY['signup'::"text", 'login'::"text", 'logout'::"text"])))
);


ALTER TABLE "public"."user_device_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_error_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "device_id" "uuid" NOT NULL,
    "error_type" "text" NOT NULL,
    "error_code" "text",
    "message" "text" NOT NULL,
    "context" "text",
    "severity" "text" NOT NULL,
    "device_type" "text" NOT NULL,
    "metadata" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "user_error_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"]))),
    CONSTRAINT "user_error_logs_severity_check" CHECK (("severity" = ANY (ARRAY['low'::"text", 'medium'::"text", 'high'::"text", 'critical'::"text"])))
);


ALTER TABLE "public"."user_error_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_network_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "connection_type" "text",
    "effective_type" "text",
    "downlink" numeric,
    "rtt" numeric,
    "context" "text",
    "device_type" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "device_id" "uuid" NOT NULL,
    CONSTRAINT "user_network_logs_connection_type_check" CHECK (("connection_type" = ANY (ARRAY['wifi'::"text", 'cellular'::"text", 'unknown'::"text"]))),
    CONSTRAINT "user_network_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"])))
);


ALTER TABLE "public"."user_network_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_onboarding_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "device_id" "uuid" NOT NULL,
    "step" "text" NOT NULL,
    "status" "text" NOT NULL,
    "device_type" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "user_onboarding_logs_device_type_check" CHECK (("device_type" = ANY (ARRAY['mobile'::"text", 'desktop'::"text", 'tablet'::"text"]))),
    CONSTRAINT "user_onboarding_logs_status_check" CHECK (("status" = ANY (ARRAY['started'::"text", 'completed'::"text"])))
);


ALTER TABLE "public"."user_onboarding_logs" OWNER TO "postgres";


ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_account_id_environment_key" UNIQUE ("account_id", "environment");



ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_account_id_key" UNIQUE ("account_id");



ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_provider_subscription_id_environment_key" UNIQUE ("provider_subscription_id", "environment");



ALTER TABLE ONLY "public"."billing_tiers"
    ADD CONSTRAINT "billing_tiers_code_key" UNIQUE ("code");



ALTER TABLE ONLY "public"."billing_tiers"
    ADD CONSTRAINT "billing_tiers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."business"
    ADD CONSTRAINT "business_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."cash_registers"
    ADD CONSTRAINT "cash_registers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."cash_sessions"
    ADD CONSTRAINT "cash_sessions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."categories"
    ADD CONSTRAINT "categories_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."employees"
    ADD CONSTRAINT "employees_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."page_view_logs"
    ADD CONSTRAINT "page_view_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_name_key" UNIQUE ("name");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_price_id_prod_key" UNIQUE ("stripe_price_id_prod");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_price_id_test_key" UNIQUE ("stripe_price_id_test");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_product_id_prod_key" UNIQUE ("stripe_product_id_prod");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_product_id_test_key" UNIQUE ("stripe_product_id_test");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_yearly_price_id_prod_key" UNIQUE ("stripe_yearly_price_id_prod");



ALTER TABLE ONLY "public"."plans"
    ADD CONSTRAINT "plans_stripe_yearly_price_id_test_key" UNIQUE ("stripe_yearly_price_id_test");



ALTER TABLE ONLY "public"."product_batches"
    ADD CONSTRAINT "product_batches_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."products"
    ADD CONSTRAINT "products_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."sale_items"
    ADD CONSTRAINT "sale_items_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_invoice_id_key" UNIQUE ("invoice_id");



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stock_items"
    ADD CONSTRAINT "stock_items_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stock_movements"
    ADD CONSTRAINT "stock_movements_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stores"
    ADD CONSTRAINT "stores_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscription_events"
    ADD CONSTRAINT "subscription_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscription_events"
    ADD CONSTRAINT "subscription_events_provider_event_id_environment_key" UNIQUE ("provider_event_id", "environment");



ALTER TABLE ONLY "public"."subscription_history"
    ADD CONSTRAINT "subscription_history_pkey" PRIMARY KEY ("business_id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_business_id_key" UNIQUE ("business_id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."business"
    ADD CONSTRAINT "uq_business_per_user" UNIQUE ("auth_user_id");



ALTER TABLE ONLY "public"."employees"
    ADD CONSTRAINT "uq_internal_id_store" UNIQUE ("internal_id", "store_id");



ALTER TABLE ONLY "public"."product_batches"
    ADD CONSTRAINT "uq_product_batches" UNIQUE ("product_id", "store_id", "expiration_date");



ALTER TABLE ONLY "public"."stock_items"
    ADD CONSTRAINT "uq_stock" UNIQUE ("store_id", "product_id");



ALTER TABLE ONLY "public"."user_action_logs"
    ADD CONSTRAINT "user_action_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_device_details"
    ADD CONSTRAINT "user_device_details_pkey" PRIMARY KEY ("device_id");



ALTER TABLE ONLY "public"."user_device_logs"
    ADD CONSTRAINT "user_device_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_error_logs"
    ADD CONSTRAINT "user_error_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_network_logs"
    ADD CONSTRAINT "user_network_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_onboarding_logs"
    ADD CONSTRAINT "user_onboarding_logs_pkey" PRIMARY KEY ("id");



CREATE INDEX "account_subscriptions_account_env_idx" ON "public"."account_subscriptions" USING "btree" ("account_id", "environment");



CREATE INDEX "account_subscriptions_provider_customer_idx" ON "public"."account_subscriptions" USING "btree" ("provider_customer_id");



CREATE INDEX "account_subscriptions_provider_subscription_idx" ON "public"."account_subscriptions" USING "btree" ("provider_subscription_id");



CREATE INDEX "account_subscriptions_status_idx" ON "public"."account_subscriptions" USING "btree" ("status");



CREATE INDEX "billing_tiers_entitlements_gin" ON "public"."billing_tiers" USING "gin" ("entitlements");



CREATE INDEX "billing_tiers_pricing_matrix_gin" ON "public"."billing_tiers" USING "gin" ("pricing_matrix");



CREATE INDEX "billing_tiers_stripe_config_gin" ON "public"."billing_tiers" USING "gin" ("stripe_config");



CREATE INDEX "idx_action_logs_action" ON "public"."user_action_logs" USING "btree" ("action");



CREATE INDEX "idx_action_logs_device_id" ON "public"."user_action_logs" USING "btree" ("device_id");



CREATE INDEX "idx_action_logs_user_id" ON "public"."user_action_logs" USING "btree" ("user_id");



CREATE INDEX "idx_device_details_browser" ON "public"."user_device_details" USING "btree" ("browser");



CREATE INDEX "idx_device_details_device_type" ON "public"."user_device_details" USING "btree" ("device_type");



CREATE INDEX "idx_device_details_user_id" ON "public"."user_device_details" USING "btree" ("user_id");



CREATE INDEX "idx_error_logs_context" ON "public"."user_error_logs" USING "btree" ("context");



CREATE INDEX "idx_error_logs_device_id" ON "public"."user_error_logs" USING "btree" ("device_id");



CREATE INDEX "idx_error_logs_error_type" ON "public"."user_error_logs" USING "btree" ("error_type");



CREATE INDEX "idx_error_logs_severity" ON "public"."user_error_logs" USING "btree" ("severity");



CREATE INDEX "idx_error_logs_user_id" ON "public"."user_error_logs" USING "btree" ("user_id");



CREATE INDEX "idx_network_context" ON "public"."user_network_logs" USING "btree" ("context");



CREATE INDEX "idx_network_device_id" ON "public"."user_network_logs" USING "btree" ("device_id");



CREATE INDEX "idx_network_user_id" ON "public"."user_network_logs" USING "btree" ("user_id");



CREATE INDEX "idx_onboarding_device_id" ON "public"."user_onboarding_logs" USING "btree" ("device_id");



CREATE INDEX "idx_onboarding_step" ON "public"."user_onboarding_logs" USING "btree" ("step");



CREATE INDEX "idx_onboarding_user_id" ON "public"."user_onboarding_logs" USING "btree" ("user_id");



CREATE INDEX "idx_page_views_device_id" ON "public"."page_view_logs" USING "btree" ("device_id");



CREATE INDEX "idx_page_views_pathname" ON "public"."page_view_logs" USING "btree" ("pathname");



CREATE INDEX "idx_page_views_user_id" ON "public"."page_view_logs" USING "btree" ("user_id");



CREATE INDEX "idx_user_device_logs_device_id" ON "public"."user_device_logs" USING "btree" ("device_id");



CREATE INDEX "idx_user_device_logs_event_type" ON "public"."user_device_logs" USING "btree" ("event_type");



CREATE INDEX "idx_user_device_logs_user_id" ON "public"."user_device_logs" USING "btree" ("user_id");



CREATE INDEX "subscription_events_event_type_idx" ON "public"."subscription_events" USING "btree" ("provider_event_type");



CREATE INDEX "subscription_events_payload_gin" ON "public"."subscription_events" USING "gin" ("payload");



CREATE INDEX "subscription_events_subscription_created_at_idx" ON "public"."subscription_events" USING "btree" ("subscription_id", "created_at" DESC);



CREATE UNIQUE INDEX "uq_employee_user_store_not_null" ON "public"."employees" USING "btree" ("auth_user_id", "store_id") WHERE ("auth_user_id" IS NOT NULL);



CREATE UNIQUE INDEX "uq_open_session_open_only" ON "public"."cash_sessions" USING "btree" ("cash_register_id") WHERE ("status" = 'open'::"public"."cash_session_status");



CREATE OR REPLACE TRIGGER "tg_apply_stock_movement" AFTER INSERT ON "public"."stock_movements" FOR EACH ROW EXECUTE FUNCTION "app"."apply_stock_movement"();



CREATE OR REPLACE TRIGGER "tg_touch_cash_registers" BEFORE UPDATE ON "public"."cash_registers" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_cash_sessions" BEFORE UPDATE ON "public"."cash_sessions" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_employees" BEFORE UPDATE ON "public"."employees" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_product_batches" BEFORE UPDATE ON "public"."product_batches" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_products" BEFORE UPDATE ON "public"."products" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_sales" BEFORE UPDATE ON "public"."sales" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tg_touch_stores" BEFORE UPDATE ON "public"."stores" FOR EACH ROW EXECUTE FUNCTION "app"."touch_updated_at"();



CREATE OR REPLACE TRIGGER "tr_log_subscription_change" BEFORE UPDATE ON "public"."subscriptions" FOR EACH ROW EXECUTE FUNCTION "public"."log_subscription_change"();



CREATE OR REPLACE TRIGGER "trg_account_subscriptions_updated_at" BEFORE UPDATE ON "public"."account_subscriptions" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_billing_tiers_updated_at" BEFORE UPDATE ON "public"."billing_tiers" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "trg_handle_monthly_plan_change" BEFORE UPDATE ON "public"."subscriptions" FOR EACH ROW WHEN (("new"."provider_price_id" IS DISTINCT FROM "old"."provider_price_id")) EXECUTE FUNCTION "public"."handle_monthly_plan_change"();



ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_billing_tier_id_fkey" FOREIGN KEY ("billing_tier_id") REFERENCES "public"."billing_tiers"("id");



ALTER TABLE ONLY "public"."account_subscriptions"
    ADD CONSTRAINT "account_subscriptions_previous_billing_tier_id_fkey" FOREIGN KEY ("previous_billing_tier_id") REFERENCES "public"."billing_tiers"("id");



ALTER TABLE ONLY "public"."business"
    ADD CONSTRAINT "business_auth_user_id_fkey" FOREIGN KEY ("auth_user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."cash_registers"
    ADD CONSTRAINT "cash_registers_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."cash_sessions"
    ADD CONSTRAINT "cash_sessions_cash_register_id_fkey" FOREIGN KEY ("cash_register_id") REFERENCES "public"."cash_registers"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."cash_sessions"
    ADD CONSTRAINT "cash_sessions_closed_by_employee_id_fkey" FOREIGN KEY ("closed_by_employee_id") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."cash_sessions"
    ADD CONSTRAINT "cash_sessions_opened_by_employee_id_fkey" FOREIGN KEY ("opened_by_employee_id") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."cash_sessions"
    ADD CONSTRAINT "cash_sessions_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."categories"
    ADD CONSTRAINT "categories_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."employees"
    ADD CONSTRAINT "employees_business_id_fkey" FOREIGN KEY ("business_id") REFERENCES "public"."business"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."employees"
    ADD CONSTRAINT "employees_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."page_view_logs"
    ADD CONSTRAINT "page_view_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."product_batches"
    ADD CONSTRAINT "product_batches_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."product_batches"
    ADD CONSTRAINT "product_batches_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "public"."products"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."product_batches"
    ADD CONSTRAINT "product_batches_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."products"
    ADD CONSTRAINT "products_category_id_fkey" FOREIGN KEY ("category_id") REFERENCES "public"."categories"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."products"
    ADD CONSTRAINT "products_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."sale_items"
    ADD CONSTRAINT "sale_items_employee_id_fkey" FOREIGN KEY ("employee_id") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."sale_items"
    ADD CONSTRAINT "sale_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "public"."products"("id");



ALTER TABLE ONLY "public"."sale_items"
    ADD CONSTRAINT "sale_items_sale_id_fkey" FOREIGN KEY ("sale_id") REFERENCES "public"."sales"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."sale_items"
    ADD CONSTRAINT "sale_items_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_business_id_fkey" FOREIGN KEY ("business_id") REFERENCES "public"."business"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_cash_register_id_fkey" FOREIGN KEY ("cash_register_id") REFERENCES "public"."cash_registers"("id");



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_cash_session_id_fkey" FOREIGN KEY ("cash_session_id") REFERENCES "public"."cash_sessions"("id");



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_employee_id_fkey" FOREIGN KEY ("employee_id") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."sales"
    ADD CONSTRAINT "sales_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stock_items"
    ADD CONSTRAINT "stock_items_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "public"."products"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stock_items"
    ADD CONSTRAINT "stock_items_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stock_movements"
    ADD CONSTRAINT "stock_movements_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "public"."employees"("id");



ALTER TABLE ONLY "public"."stock_movements"
    ADD CONSTRAINT "stock_movements_product_id_fkey" FOREIGN KEY ("product_id") REFERENCES "public"."products"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stock_movements"
    ADD CONSTRAINT "stock_movements_store_id_fkey" FOREIGN KEY ("store_id") REFERENCES "public"."stores"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stores"
    ADD CONSTRAINT "stores_business_id_fkey" FOREIGN KEY ("business_id") REFERENCES "public"."business"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subscription_events"
    ADD CONSTRAINT "subscription_events_new_billing_tier_id_fkey" FOREIGN KEY ("new_billing_tier_id") REFERENCES "public"."billing_tiers"("id");



ALTER TABLE ONLY "public"."subscription_events"
    ADD CONSTRAINT "subscription_events_old_billing_tier_id_fkey" FOREIGN KEY ("old_billing_tier_id") REFERENCES "public"."billing_tiers"("id");



ALTER TABLE ONLY "public"."subscription_events"
    ADD CONSTRAINT "subscription_events_subscription_id_fkey" FOREIGN KEY ("subscription_id") REFERENCES "public"."account_subscriptions"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subscription_history"
    ADD CONSTRAINT "subscription_history_business_id_fkey" FOREIGN KEY ("business_id") REFERENCES "public"."business"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subscription_history"
    ADD CONSTRAINT "subscription_history_new_plan_id_fkey" FOREIGN KEY ("new_plan_id") REFERENCES "public"."plans"("id");



ALTER TABLE ONLY "public"."subscription_history"
    ADD CONSTRAINT "subscription_history_old_plan_id_fkey" FOREIGN KEY ("old_plan_id") REFERENCES "public"."plans"("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_business_id_fkey" FOREIGN KEY ("business_id") REFERENCES "public"."business"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_last_plan_id_fkey" FOREIGN KEY ("last_plan_id") REFERENCES "public"."plans"("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_plan_id_fkey" FOREIGN KEY ("plan_id") REFERENCES "public"."plans"("id");



ALTER TABLE ONLY "public"."user_action_logs"
    ADD CONSTRAINT "user_action_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_device_details"
    ADD CONSTRAINT "user_device_details_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_device_logs"
    ADD CONSTRAINT "user_device_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_error_logs"
    ADD CONSTRAINT "user_error_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."user_network_logs"
    ADD CONSTRAINT "user_network_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_onboarding_logs"
    ADD CONSTRAINT "user_onboarding_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE "public"."account_subscriptions" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "account_subscriptions_delete_service_role" ON "public"."account_subscriptions" FOR DELETE TO "service_role" USING (true);



CREATE POLICY "account_subscriptions_insert_service_role" ON "public"."account_subscriptions" FOR INSERT TO "service_role" WITH CHECK (true);



CREATE POLICY "account_subscriptions_select_owner" ON "public"."account_subscriptions" FOR SELECT TO "authenticated" USING (("account_id" = "auth"."uid"()));



CREATE POLICY "account_subscriptions_update_service_role" ON "public"."account_subscriptions" FOR UPDATE TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."billing_tiers" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "billing_tiers_delete_service_role" ON "public"."billing_tiers" FOR DELETE TO "service_role" USING (true);



CREATE POLICY "billing_tiers_insert_service_role" ON "public"."billing_tiers" FOR INSERT TO "service_role" WITH CHECK (true);



CREATE POLICY "billing_tiers_select_anon" ON "public"."billing_tiers" FOR SELECT TO "anon" USING (("is_active" = true));



CREATE POLICY "billing_tiers_select_authenticated" ON "public"."billing_tiers" FOR SELECT TO "authenticated" USING (("is_active" = true));



CREATE POLICY "billing_tiers_update_service_role" ON "public"."billing_tiers" FOR UPDATE TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."business" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."cash_registers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."cash_sessions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."categories" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."employees" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "insert own device details" ON "public"."user_device_details" FOR INSERT WITH CHECK (("user_id" = "auth"."uid"()));



CREATE POLICY "insert own device logs" ON "public"."user_device_logs" FOR INSERT WITH CHECK (("user_id" = "auth"."uid"()));



CREATE POLICY "insert own error logs" ON "public"."user_error_logs" FOR INSERT WITH CHECK ((("user_id" = "auth"."uid"()) OR ("user_id" IS NULL)));



CREATE POLICY "insert own network logs" ON "public"."user_network_logs" FOR INSERT WITH CHECK (("user_id" = "auth"."uid"()));



CREATE POLICY "insert own onboarding logs" ON "public"."user_onboarding_logs" FOR INSERT WITH CHECK (("user_id" = "auth"."uid"()));



CREATE POLICY "insert own page views" ON "public"."page_view_logs" FOR INSERT WITH CHECK (("user_id" = "auth"."uid"()));



ALTER TABLE "public"."page_view_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."plans" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."product_batches" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."products" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."sale_items" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."sales" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "sel_business_owner" ON "public"."business" FOR SELECT USING (("auth_user_id" = "auth"."uid"()));



CREATE POLICY "sel_cash_registers_store" ON "public"."cash_registers" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "cash_registers"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_cash_sessions_store" ON "public"."cash_sessions" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "cash_sessions"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_categories_store" ON "public"."categories" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "categories"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_employees_same_business" ON "public"."employees" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."business_id" = "employees"."business_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_products_store" ON "public"."products" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "products"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_sale_items_store" ON "public"."sale_items" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "sale_items"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_stock_items_store" ON "public"."stock_items" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "stock_items"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_stock_movs_store" ON "public"."stock_movements" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."store_id" = "stock_movements"."store_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "sel_stores_same_business" ON "public"."stores" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."employees" "e"
  WHERE (("e"."business_id" = "stores"."business_id") AND ("e"."auth_user_id" = "auth"."uid"()) AND "e"."is_active"))));



CREATE POLICY "select own device details" ON "public"."user_device_details" FOR SELECT USING (("user_id" = "auth"."uid"()));



CREATE POLICY "select own device logs" ON "public"."user_device_logs" FOR SELECT USING (("user_id" = "auth"."uid"()));



CREATE POLICY "select own error logs" ON "public"."user_error_logs" FOR SELECT USING ((("user_id" = "auth"."uid"()) OR ("user_id" IS NULL)));



CREATE POLICY "select own network logs" ON "public"."user_network_logs" FOR SELECT USING (("user_id" = "auth"."uid"()));



CREATE POLICY "select own onboarding logs" ON "public"."user_onboarding_logs" FOR SELECT USING (("user_id" = "auth"."uid"()));



CREATE POLICY "select own page views" ON "public"."page_view_logs" FOR SELECT USING (("user_id" = "auth"."uid"()));



ALTER TABLE "public"."stock_items" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stock_movements" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stores" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."subscription_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "subscription_events_delete_service_role" ON "public"."subscription_events" FOR DELETE TO "service_role" USING (true);



CREATE POLICY "subscription_events_insert_service_role" ON "public"."subscription_events" FOR INSERT TO "service_role" WITH CHECK (true);



CREATE POLICY "subscription_events_select_owner" ON "public"."subscription_events" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."account_subscriptions" "s"
  WHERE (("s"."id" = "subscription_events"."subscription_id") AND ("s"."account_id" = "auth"."uid"())))));



CREATE POLICY "subscription_events_update_service_role" ON "public"."subscription_events" FOR UPDATE TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."subscription_history" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."subscriptions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_action_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_device_details" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_device_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_error_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_network_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_onboarding_logs" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";


GRANT USAGE ON SCHEMA "app" TO "authenticated";
GRANT USAGE ON SCHEMA "app" TO "anon";






GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";






GRANT ALL ON TABLE "public"."employees" TO "anon";
GRANT ALL ON TABLE "public"."employees" TO "authenticated";
GRANT ALL ON TABLE "public"."employees" TO "service_role";



REVOKE ALL ON FUNCTION "app"."get_authed_employee"("p_employee_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "app"."get_authed_employee"("p_employee_id" "uuid") TO "authenticated";






















































































































































GRANT ALL ON FUNCTION "public"."_resolve_billing_tier_by_price"("p_environment" "text", "p_price_id" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."_resolve_billing_tier_by_price"("p_environment" "text", "p_price_id" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."_resolve_billing_tier_by_price"("p_environment" "text", "p_price_id" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."accept_invitation"("p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."accept_invitation"("p_store_id" "uuid", "p_role" "public"."employee_role", "p_full_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_store_id" "uuid", "p_role" "public"."employee_role", "p_full_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."accept_invitation"("p_store_id" "uuid", "p_role" "public"."employee_role", "p_full_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."add_fefo_stock_emergency"("p_store_id" "uuid", "p_product_id" "uuid", "p_qty" numeric, "p_expiration_date" "date", "p_cash_register_id" "uuid", "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."add_fefo_stock_emergency"("p_store_id" "uuid", "p_product_id" "uuid", "p_qty" numeric, "p_expiration_date" "date", "p_cash_register_id" "uuid", "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_fefo_stock_emergency"("p_store_id" "uuid", "p_product_id" "uuid", "p_qty" numeric, "p_expiration_date" "date", "p_cash_register_id" "uuid", "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."add_product_stock"("p_product_id" "uuid", "p_store_id" "uuid", "p_cash_register_id" "uuid", "p_units" integer, "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."add_product_stock"("p_product_id" "uuid", "p_store_id" "uuid", "p_cash_register_id" "uuid", "p_units" integer, "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_product_stock"("p_product_id" "uuid", "p_store_id" "uuid", "p_cash_register_id" "uuid", "p_units" integer, "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_cost" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."add_stock_with_expiration"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_expiration_date" timestamp with time zone, "p_cost" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."add_stock_with_expiration"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_expiration_date" timestamp with time zone, "p_cost" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."add_stock_with_expiration"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_expiration_date" timestamp with time zone, "p_cost" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."cancel_sale"("p_sale_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."cancel_sale"("p_sale_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cancel_sale"("p_sale_id" "uuid") TO "service_role";



GRANT ALL ON TABLE "public"."cash_registers" TO "anon";
GRANT ALL ON TABLE "public"."cash_registers" TO "authenticated";
GRANT ALL ON TABLE "public"."cash_registers" TO "service_role";



GRANT ALL ON FUNCTION "public"."change_cash_register_pin"("p_cash_register_id" "uuid", "p_new_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."change_cash_register_pin"("p_cash_register_id" "uuid", "p_new_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."change_cash_register_pin"("p_cash_register_id" "uuid", "p_new_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."check_employee_exists_with_role"("p_store_id" "uuid", "p_email" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."check_employee_exists_with_role"("p_store_id" "uuid", "p_email" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."check_employee_exists_with_role"("p_store_id" "uuid", "p_email" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."check_user_business_status"() TO "anon";
GRANT ALL ON FUNCTION "public"."check_user_business_status"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."check_user_business_status"() TO "service_role";



GRANT ALL ON FUNCTION "public"."close_cash_register"("p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."close_cash_register"("p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."close_cash_register"("p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric, "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric, "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."close_cash_session"("p_session_id" "uuid", "p_closing_cash" numeric, "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."consume_stock_fefo"("p_store_id" "uuid", "p_product_id" "uuid", "p_quantity" numeric, "p_ref_sale_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."consume_stock_fefo"("p_store_id" "uuid", "p_product_id" "uuid", "p_quantity" numeric, "p_ref_sale_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."consume_stock_fefo"("p_store_id" "uuid", "p_product_id" "uuid", "p_quantity" numeric, "p_ref_sale_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_business"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_business_account"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_business_account"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_business_account"("p_store_name" "text", "p_register_name" "text", "p_employee_name" "text", "p_country" "text", "p_currency_code" "text", "p_pin_hash" "text", "p_city" "text", "p_store_type" "text", "p_employee_count" "text", "p_uses_pos_system" boolean, "p_previous_pos_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_cash_register"("p_store_id" "uuid", "p_name" "text", "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_cash_register"("p_store_id" "uuid", "p_name" "text", "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_cash_register"("p_store_id" "uuid", "p_name" "text", "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_invitation_employee"("p_store_id" "uuid", "p_email" "text", "p_full_name" "text", "p_role" "public"."employee_role", "p_internal_id" "text", "p_pin_hash" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_invitation_employee"("p_store_id" "uuid", "p_email" "text", "p_full_name" "text", "p_role" "public"."employee_role", "p_internal_id" "text", "p_pin_hash" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_invitation_employee"("p_store_id" "uuid", "p_email" "text", "p_full_name" "text", "p_role" "public"."employee_role", "p_internal_id" "text", "p_pin_hash" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid") TO "service_role";



GRANT ALL ON TABLE "public"."products" TO "anon";
GRANT ALL ON TABLE "public"."products" TO "authenticated";
GRANT ALL ON TABLE "public"."products" TO "service_role";



GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid", "p_barcode" "text", "p_has_expiration" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid", "p_barcode" "text", "p_has_expiration" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_product"("p_store_id" "uuid", "p_name" "text", "p_sku" "text", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_tax" numeric, "p_category_id" "uuid", "p_barcode" "text", "p_has_expiration" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone, "p_is_offline" boolean, "p_change_amount" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone, "p_is_offline" boolean, "p_change_amount" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_sale"("p_store_id" "uuid", "p_cash_session_id" "uuid", "p_items" "jsonb", "p_method" "public"."payment_method", "p_amount" numeric, "p_invoice_id" bigint, "p_money_received" numeric, "p_sale_date" timestamp with time zone, "p_is_offline" boolean, "p_change_amount" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."create_store"("p_business_id" "uuid", "p_store_name" "text", "p_currency_code" "text", "p_country" "text", "p_city" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."create_store"("p_business_id" "uuid", "p_store_name" "text", "p_currency_code" "text", "p_country" "text", "p_city" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."create_store"("p_business_id" "uuid", "p_store_name" "text", "p_currency_code" "text", "p_country" "text", "p_city" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."current_employee_in_store"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."current_employee_in_store"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."current_employee_in_store"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."deactivate_employee"("p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."deactivate_employee"("p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."deactivate_employee"("p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."delete_cash_register"("p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."delete_cash_register"("p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."delete_cash_register"("p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."delete_product"("p_product_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."delete_product"("p_product_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."delete_product"("p_product_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."edit_cash_register"("p_cash_register_id" "uuid", "p_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."edit_cash_register"("p_cash_register_id" "uuid", "p_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."edit_cash_register"("p_cash_register_id" "uuid", "p_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."edit_product"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."edit_product"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."edit_product"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_secondary_price" numeric, "p_tertiary_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."edit_store"("p_store_id" "uuid", "p_name" "text", "p_address" "text", "p_phone" "text", "p_logo_url" "text", "p_currency_code" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."edit_store"("p_store_id" "uuid", "p_name" "text", "p_address" "text", "p_phone" "text", "p_logo_url" "text", "p_currency_code" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."edit_store"("p_store_id" "uuid", "p_name" "text", "p_address" "text", "p_phone" "text", "p_logo_url" "text", "p_currency_code" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."enforce_cash_register_limit"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."enforce_cash_register_limit"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."enforce_cash_register_limit"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."enforce_employee_limit"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."enforce_employee_limit"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."enforce_employee_limit"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."enforce_plan_limits"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."enforce_plan_limits"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."enforce_plan_limits"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_active_subscription"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_active_subscription"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_active_subscription"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid", "p_product_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid", "p_product_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_batches_with_stock"("p_store_id" "uuid", "p_product_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean, "p_environment" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean, "p_environment" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean, "p_environment" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_billing_tiers"("p_country_code" "text", "p_include_stripe_ids" boolean, "p_environment" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_cash_register_by_id"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_cash_register_by_id"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_cash_register_by_id"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_cash_registers_by_employee"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_cash_registers_by_employee"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_cash_registers_by_employee"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_current_plan"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_current_plan"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_current_plan"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_current_plan_for_business"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_current_plan_for_business"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_current_plan_for_business"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_employee_for_edit"("p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_employee_for_edit"("p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_employee_for_edit"("p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_expired_batches"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_expired_batches"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_expired_batches"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_expiring_batches"("p_store_id" "uuid", "p_days" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."get_expiring_batches"("p_store_id" "uuid", "p_days" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_expiring_batches"("p_store_id" "uuid", "p_days" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_monthly_plan_changes"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_monthly_plan_changes"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_monthly_plan_changes"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_monthly_sales_comparison"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_monthly_sales_comparison"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_monthly_sales_comparison"("p_store_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text", "p_include_stripe_ids" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text", "p_include_stripe_ids" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text", "p_include_stripe_ids" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_my_subscription"("p_employee_id" "uuid", "p_environment" "text", "p_include_stripe_ids" boolean) TO "service_role";



REVOKE ALL ON FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_my_subscription_usage"("p_store_id" "uuid", "p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_open_cash_session"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_open_cash_session"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_open_cash_session"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_or_create_stripe_customer"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text", "use_test_mode" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text", "use_test_mode" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_plan_by_price_id"("p_price_id" "text", "use_test_mode" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_plan_usage"("p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_plan_usage"("p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_plan_usage"("p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_pos_context"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_pos_context"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_pos_context"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_recent_sales"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_recent_sales"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_recent_sales"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_sale_by_id"("p_sale_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_sale_by_id"("p_sale_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_sale_by_id"("p_sale_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_sales_by_register"("p_cash_register_id" "uuid", "p_cash_session_id" "uuid", "p_invoice_id" bigint, "p_limit" integer, "p_offset" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."get_sales_by_register"("p_cash_register_id" "uuid", "p_cash_session_id" "uuid", "p_invoice_id" bigint, "p_limit" integer, "p_offset" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_sales_by_register"("p_cash_register_id" "uuid", "p_cash_session_id" "uuid", "p_invoice_id" bigint, "p_limit" integer, "p_offset" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid", "p_limit" integer, "p_offset" integer, "p_sale_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid", "p_limit" integer, "p_offset" integer, "p_sale_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_sales_history"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone, "p_status" "public"."sale_status", "p_employee_id" "uuid", "p_limit" integer, "p_offset" integer, "p_sale_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_sales_trend"("p_store_id" "uuid", "p_range" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_sales_trend"("p_store_id" "uuid", "p_range" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_sales_trend"("p_store_id" "uuid", "p_range" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_stock"("p_store" "uuid", "p_product" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_stock"("p_store" "uuid", "p_product" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_stock"("p_store" "uuid", "p_product" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric, "p_limit" integer, "p_offset" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric, "p_limit" integer, "p_offset" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_stock_movements"("p_store_id" "uuid", "p_type" "text", "p_from_date" timestamp with time zone, "p_to_date" timestamp with time zone, "p_product_id" "uuid", "p_min_qty" numeric, "p_max_qty" numeric, "p_limit" integer, "p_offset" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_store_by_id"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_store_by_id"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_store_by_id"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_store_cash_registers"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_store_cash_registers"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_store_cash_registers"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_store_cash_registers_context"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_store_cash_registers_context"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_store_cash_registers_context"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_store_employees"("p_store_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_store_employees"("p_store_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_store_employees"("p_store_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_store_products"("p_store_id" "uuid", "p_search" "text", "p_product_id" "text", "p_sku" "text", "p_status" "public"."product_status", "p_limit" integer, "p_offset" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."get_store_products"("p_store_id" "uuid", "p_search" "text", "p_product_id" "text", "p_sku" "text", "p_status" "public"."product_status", "p_limit" integer, "p_offset" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_store_products"("p_store_id" "uuid", "p_search" "text", "p_product_id" "text", "p_sku" "text", "p_status" "public"."product_status", "p_limit" integer, "p_offset" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_subscription"("use_test_mode" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_subscription"("use_test_mode" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_subscription"("use_test_mode" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_subscription_by_customer"("p_provider_customer_id" "text", "use_test_mode" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_subscription_by_customer"("p_provider_customer_id" "text", "use_test_mode" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_subscription_by_customer"("p_provider_customer_id" "text", "use_test_mode" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_subscription_by_store"("p_store_id" "uuid", "use_test_mode" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_subscription_by_store"("p_store_id" "uuid", "use_test_mode" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_subscription_by_store"("p_store_id" "uuid", "use_test_mode" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_trial_status"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_trial_status"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_trial_status"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_analytics_rcp"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_analytics_rcp"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_analytics_rcp"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_insights"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_insights"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_insights"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_progress"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_progress"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_progress"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_progress"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_progress"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_progress"("p_store_id" "uuid", "p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_stores"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_stores"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_stores"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_summary"() TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_summary"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_summary"() TO "service_role";



GRANT ALL ON FUNCTION "public"."get_waste_report"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."get_waste_report"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_waste_report"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_waste_report_detailed"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."get_waste_report_detailed"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_waste_report_detailed"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_waste_vs_sales_summary"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."get_waste_vs_sales_summary"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_waste_vs_sales_summary"("p_store_id" "uuid", "p_start_date" timestamp with time zone, "p_end_date" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_monthly_plan_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_monthly_plan_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_monthly_plan_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_or_update_device_details"("p_device_id" "uuid", "p_user_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_or_update_device_details"("p_device_id" "uuid", "p_user_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_or_update_device_details"("p_device_id" "uuid", "p_user_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_page_view_log"("p_device_id" "uuid", "p_device_type" "text", "p_pathname" "text", "p_referrer" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_page_view_log"("p_device_id" "uuid", "p_device_type" "text", "p_pathname" "text", "p_referrer" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_page_view_log"("p_device_id" "uuid", "p_device_type" "text", "p_pathname" "text", "p_referrer" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_action_log"("p_action" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_action_log"("p_action" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_action_log"("p_action" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_device_if_not_exists"("p_device_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_device_if_not_exists"("p_device_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_device_if_not_exists"("p_device_id" "uuid", "p_device_type" "text", "p_os" "text", "p_os_version" "text", "p_browser" "text", "p_browser_version" "text", "p_screen_width" integer, "p_screen_height" integer, "p_pixel_ratio" numeric, "p_cpu_cores" integer, "p_memory_gb" numeric, "p_language" "text", "p_timezone" "text", "p_dark_mode" boolean, "p_touch_support" boolean, "p_cookies_enabled" boolean, "p_online" boolean, "p_connection_effective" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_device_log"("p_device_id" "uuid", "p_event_type" "text", "p_device_type" "text", "p_os" "text", "p_browser" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_device_log"("p_device_id" "uuid", "p_event_type" "text", "p_device_type" "text", "p_os" "text", "p_browser" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_device_log"("p_device_id" "uuid", "p_event_type" "text", "p_device_type" "text", "p_os" "text", "p_browser" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_error_log"("p_error_type" "text", "p_error_code" "text", "p_message" "text", "p_context" "text", "p_severity" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_error_log"("p_error_type" "text", "p_error_code" "text", "p_message" "text", "p_context" "text", "p_severity" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_error_log"("p_error_type" "text", "p_error_code" "text", "p_message" "text", "p_context" "text", "p_severity" "text", "p_device_id" "uuid", "p_device_type" "text", "p_metadata" "jsonb") TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_network_log"("p_connection_type" "text", "p_context" "text", "p_device_id" "uuid", "p_device_type" "text", "p_downlink" numeric, "p_effective_type" "text", "p_rtt" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_network_log"("p_connection_type" "text", "p_context" "text", "p_device_id" "uuid", "p_device_type" "text", "p_downlink" numeric, "p_effective_type" "text", "p_rtt" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_network_log"("p_connection_type" "text", "p_context" "text", "p_device_id" "uuid", "p_device_type" "text", "p_downlink" numeric, "p_effective_type" "text", "p_rtt" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_user_onboarding_log"("p_step" "text", "p_status" "text", "p_device_type" "text", "p_device_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_user_onboarding_log"("p_step" "text", "p_status" "text", "p_device_type" "text", "p_device_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_user_onboarding_log"("p_step" "text", "p_status" "text", "p_device_type" "text", "p_device_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text", "p_auth_user_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text", "p_auth_user_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."invite_employee"("p_store_id" "uuid", "p_email" "text", "p_role" "public"."employee_role", "p_full_name" "text", "p_auth_user_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."list_public_plans"("p_store_id" "uuid", "p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."log_subscription_change"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_subscription_change"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_subscription_change"() TO "service_role";



GRANT ALL ON FUNCTION "public"."log_subscription_event"("p_subscription_id" "uuid", "p_environment" "text", "p_provider_event_id" "text", "p_provider_event_type" "text", "p_provider" "text", "p_payload" "jsonb", "p_old_status" "text", "p_new_status" "text", "p_old_billing_tier_id" "uuid", "p_new_billing_tier_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."log_subscription_event"("p_subscription_id" "uuid", "p_environment" "text", "p_provider_event_id" "text", "p_provider_event_type" "text", "p_provider" "text", "p_payload" "jsonb", "p_old_status" "text", "p_new_status" "text", "p_old_billing_tier_id" "uuid", "p_new_billing_tier_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_subscription_event"("p_subscription_id" "uuid", "p_environment" "text", "p_provider_event_id" "text", "p_provider_event_type" "text", "p_provider" "text", "p_payload" "jsonb", "p_old_status" "text", "p_new_status" "text", "p_old_billing_tier_id" "uuid", "p_new_billing_tier_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."mark_batch_as_expired"("p_store_id" "uuid", "p_batch_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."mark_batch_as_expired"("p_store_id" "uuid", "p_batch_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."mark_batch_as_expired"("p_store_id" "uuid", "p_batch_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."mark_payment_failed"("p_account_id" "uuid", "p_environment" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."mark_payment_failed"("p_account_id" "uuid", "p_environment" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."mark_payment_failed"("p_account_id" "uuid", "p_environment" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."mark_payment_succeeded"("p_account_id" "uuid", "p_environment" "text", "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."mark_payment_succeeded"("p_account_id" "uuid", "p_environment" "text", "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."mark_payment_succeeded"("p_account_id" "uuid", "p_environment" "text", "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."mark_subscription_canceled_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_canceled_at" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."mark_subscription_canceled_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_canceled_at" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."mark_subscription_canceled_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_canceled_at" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."nmnmcreate_business"("p_business_name" "text", "p_store_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."open_cash_register"("p_cash_register_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."open_cash_register"("p_cash_register_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."open_cash_register"("p_cash_register_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric, "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric, "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."open_cash_session"("p_cash_register_id" "uuid", "p_opening_cash" numeric, "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."print_sale_receipt"("p_sale_id" "uuid", "p_format" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."print_sale_receipt"("p_sale_id" "uuid", "p_format" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."print_sale_receipt"("p_sale_id" "uuid", "p_format" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_business_id" "uuid", "p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_business_id" "uuid", "p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."record_stripe_trial"("p_business_id" "uuid", "p_provider_subscription_id" "text", "p_provider_customer_id" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."remove_stock"("p_store" "uuid", "p_product" "uuid", "p_qty" numeric, "p_reason" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."remove_stock_with_exp"("p_store_id" "uuid", "p_batch_id" "uuid", "p_qty" numeric, "p_reason" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."remove_stock_with_exp"("p_store_id" "uuid", "p_batch_id" "uuid", "p_qty" numeric, "p_reason" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."remove_stock_with_exp"("p_store_id" "uuid", "p_batch_id" "uuid", "p_qty" numeric, "p_reason" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."require_employee_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."require_owner_session"("p_store_id" "uuid", "p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_business_deep_stats"("p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_business_deep_stats"("p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_business_deep_stats"("p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_business_overview"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_business_overview"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_business_overview"() TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_active_businesses"("p_days" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_active_businesses"("p_days" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_active_businesses"("p_days" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_business_growth"("p_interval" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_business_growth"("p_interval" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_business_growth"("p_interval" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_daily_usage"("p_days" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_daily_usage"("p_days" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_daily_usage"("p_days" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_inactive_businesses"("p_days" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_inactive_businesses"("p_days" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_inactive_businesses"("p_days" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_plan_distribution"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_plan_distribution"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_plan_distribution"() TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_revenue_growth"("p_interval" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_revenue_growth"("p_interval" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_revenue_growth"("p_interval" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_store_activity"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_store_activity"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_store_activity"() TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_chart_time_to_first_sale"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_chart_time_to_first_sale"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_chart_time_to_first_sale"() TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_employees_first_sale"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_employees_first_sale"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_employees_first_sale"() TO "service_role";



GRANT ALL ON FUNCTION "public"."rpc_store_full_stats"() TO "anon";
GRANT ALL ON FUNCTION "public"."rpc_store_full_stats"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."rpc_store_full_stats"() TO "service_role";



GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_query" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_query" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_query" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_term" "text", "p_mode" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_term" "text", "p_mode" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."search_products"("p_store_id" "uuid", "p_term" "text", "p_mode" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_product_image"("p_product_id" "uuid", "p_image_url" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."set_product_image"("p_product_id" "uuid", "p_image_url" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_product_image"("p_product_id" "uuid", "p_image_url" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_store_logo"("p_store_id" "uuid", "p_logo_url" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."set_store_logo"("p_store_id" "uuid", "p_logo_url" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_store_logo"("p_store_id" "uuid", "p_logo_url" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_subscription_status"("p_provider_subscription_id" "text", "p_status" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."set_subscription_status"("p_provider_subscription_id" "text", "p_status" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_subscription_status"("p_provider_subscription_id" "text", "p_status" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."start_free_trial"() TO "anon";
GRANT ALL ON FUNCTION "public"."start_free_trial"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."start_free_trial"() TO "service_role";



GRANT ALL ON FUNCTION "public"."toggle_cash_register_status"("p_cash_register_id" "uuid", "p_active" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."toggle_cash_register_status"("p_cash_register_id" "uuid", "p_active" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."toggle_cash_register_status"("p_cash_register_id" "uuid", "p_active" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."toggle_employee_status"("p_employee_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."toggle_employee_status"("p_employee_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."toggle_employee_status"("p_employee_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."toggle_product_status"("p_product_id" "uuid", "p_active" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."toggle_product_status"("p_product_id" "uuid", "p_active" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."toggle_product_status"("p_product_id" "uuid", "p_active" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."toggle_store_active"("p_store_id" "uuid", "p_active" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."toggle_store_active"("p_store_id" "uuid", "p_active" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."toggle_store_active"("p_store_id" "uuid", "p_active" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."update_employee_data"("p_employee_id" "uuid", "p_full_name" "text", "p_phone" "text", "p_second_phone" "text", "p_requieres_pin" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."update_employee_data"("p_employee_id" "uuid", "p_full_name" "text", "p_phone" "text", "p_second_phone" "text", "p_requieres_pin" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_employee_data"("p_employee_id" "uuid", "p_full_name" "text", "p_phone" "text", "p_second_phone" "text", "p_requieres_pin" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") TO "anon";
GRANT ALL ON FUNCTION "public"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_employee_role"("p_employee_id" "uuid", "p_role" "public"."employee_role") TO "service_role";



GRANT ALL ON FUNCTION "public"."update_product_info"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."update_product_info"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_product_info"("p_product_id" "uuid", "p_name" "text", "p_sku" "text", "p_category_id" "uuid", "p_price" numeric, "p_cost_price" numeric, "p_barcode" "text", "p_tax" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."update_sale_status_secure"("p_store_id" "uuid", "p_sale_id" "uuid", "p_new_status" "public"."sale_status", "p_cash_register_id" "uuid", "p_pin" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."update_sale_status_secure"("p_store_id" "uuid", "p_sale_id" "uuid", "p_new_status" "public"."sale_status", "p_cash_register_id" "uuid", "p_pin" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_sale_status_secure"("p_store_id" "uuid", "p_sale_id" "uuid", "p_new_status" "public"."sale_status", "p_cash_register_id" "uuid", "p_pin" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."update_subscription_status"("p_provider_subscription_id" "text", "p_status" "text", "p_plan_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."update_subscription_status"("p_provider_subscription_id" "text", "p_status" "text", "p_plan_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_subscription_status"("p_provider_subscription_id" "text", "p_status" "text", "p_plan_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."upsert_stripe_subscription"("p_provider" "text", "p_provider_customer_id" "text", "p_status" "text", "p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."upsert_stripe_subscription"("p_provider" "text", "p_provider_customer_id" "text", "p_status" "text", "p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."upsert_stripe_subscription"("p_provider" "text", "p_provider_customer_id" "text", "p_status" "text", "p_business_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."upsert_subscription_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_provider_customer_id" "text", "p_provider_subscription_id" "text", "p_provider_price_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text", "p_cancel_at_period_end" boolean, "p_cancel_at" timestamp with time zone, "p_canceled_at" timestamp with time zone) TO "anon";
GRANT ALL ON FUNCTION "public"."upsert_subscription_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_provider_customer_id" "text", "p_provider_subscription_id" "text", "p_provider_price_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text", "p_cancel_at_period_end" boolean, "p_cancel_at" timestamp with time zone, "p_canceled_at" timestamp with time zone) TO "authenticated";
GRANT ALL ON FUNCTION "public"."upsert_subscription_from_stripe"("p_account_id" "uuid", "p_environment" "text", "p_provider_customer_id" "text", "p_provider_subscription_id" "text", "p_provider_price_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_current_period_end" timestamp with time zone, "p_currency" "text", "p_cancel_at_period_end" boolean, "p_cancel_at" timestamp with time zone, "p_canceled_at" timestamp with time zone) TO "service_role";



GRANT ALL ON FUNCTION "public"."upsert_subscription_stripe"("p_current_period_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_plan_id" "uuid", "p_provider" "text", "p_provider_customer_id" "text", "p_provider_price_id" "text", "p_provider_product_id" "text", "p_provider_subscription_id" "text", "p_provider_subscription_item_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_canceled_at" timestamp with time zone, "p_business_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."upsert_subscription_stripe"("p_current_period_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_plan_id" "uuid", "p_provider" "text", "p_provider_customer_id" "text", "p_provider_price_id" "text", "p_provider_product_id" "text", "p_provider_subscription_id" "text", "p_provider_subscription_item_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_canceled_at" timestamp with time zone, "p_business_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."upsert_subscription_stripe"("p_current_period_end" timestamp with time zone, "p_current_period_start" timestamp with time zone, "p_plan_id" "uuid", "p_provider" "text", "p_provider_customer_id" "text", "p_provider_price_id" "text", "p_provider_product_id" "text", "p_provider_subscription_id" "text", "p_provider_subscription_item_id" "text", "p_status" "text", "p_trial_start" timestamp with time zone, "p_trial_end" timestamp with time zone, "p_canceled_at" timestamp with time zone, "p_business_id" "uuid") TO "service_role";


















GRANT ALL ON TABLE "public"."account_subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."account_subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."account_subscriptions" TO "service_role";



GRANT ALL ON TABLE "public"."billing_tiers" TO "anon";
GRANT ALL ON TABLE "public"."billing_tiers" TO "authenticated";
GRANT ALL ON TABLE "public"."billing_tiers" TO "service_role";



GRANT ALL ON TABLE "public"."business" TO "anon";
GRANT ALL ON TABLE "public"."business" TO "authenticated";
GRANT ALL ON TABLE "public"."business" TO "service_role";



GRANT ALL ON TABLE "public"."cash_sessions" TO "anon";
GRANT ALL ON TABLE "public"."cash_sessions" TO "authenticated";
GRANT ALL ON TABLE "public"."cash_sessions" TO "service_role";



GRANT ALL ON TABLE "public"."categories" TO "anon";
GRANT ALL ON TABLE "public"."categories" TO "authenticated";
GRANT ALL ON TABLE "public"."categories" TO "service_role";



GRANT ALL ON TABLE "public"."page_view_logs" TO "anon";
GRANT ALL ON TABLE "public"."page_view_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."page_view_logs" TO "service_role";



GRANT ALL ON TABLE "public"."plans" TO "anon";
GRANT ALL ON TABLE "public"."plans" TO "authenticated";
GRANT ALL ON TABLE "public"."plans" TO "service_role";



GRANT ALL ON TABLE "public"."product_batches" TO "anon";
GRANT ALL ON TABLE "public"."product_batches" TO "authenticated";
GRANT ALL ON TABLE "public"."product_batches" TO "service_role";



GRANT ALL ON TABLE "public"."sale_items" TO "anon";
GRANT ALL ON TABLE "public"."sale_items" TO "authenticated";
GRANT ALL ON TABLE "public"."sale_items" TO "service_role";



GRANT ALL ON TABLE "public"."sales" TO "anon";
GRANT ALL ON TABLE "public"."sales" TO "authenticated";
GRANT ALL ON TABLE "public"."sales" TO "service_role";



GRANT ALL ON TABLE "public"."stock_items" TO "anon";
GRANT ALL ON TABLE "public"."stock_items" TO "authenticated";
GRANT ALL ON TABLE "public"."stock_items" TO "service_role";



GRANT ALL ON TABLE "public"."stock_movements" TO "anon";
GRANT ALL ON TABLE "public"."stock_movements" TO "authenticated";
GRANT ALL ON TABLE "public"."stock_movements" TO "service_role";



GRANT ALL ON TABLE "public"."stores" TO "anon";
GRANT ALL ON TABLE "public"."stores" TO "authenticated";
GRANT ALL ON TABLE "public"."stores" TO "service_role";



GRANT ALL ON TABLE "public"."subscription_events" TO "anon";
GRANT ALL ON TABLE "public"."subscription_events" TO "authenticated";
GRANT ALL ON TABLE "public"."subscription_events" TO "service_role";



GRANT ALL ON TABLE "public"."subscription_history" TO "anon";
GRANT ALL ON TABLE "public"."subscription_history" TO "authenticated";
GRANT ALL ON TABLE "public"."subscription_history" TO "service_role";



GRANT ALL ON TABLE "public"."subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."subscriptions" TO "service_role";



GRANT ALL ON TABLE "public"."user_action_logs" TO "anon";
GRANT ALL ON TABLE "public"."user_action_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."user_action_logs" TO "service_role";



GRANT ALL ON TABLE "public"."user_device_details" TO "anon";
GRANT ALL ON TABLE "public"."user_device_details" TO "authenticated";
GRANT ALL ON TABLE "public"."user_device_details" TO "service_role";



GRANT ALL ON TABLE "public"."user_device_logs" TO "anon";
GRANT ALL ON TABLE "public"."user_device_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."user_device_logs" TO "service_role";



GRANT ALL ON TABLE "public"."user_error_logs" TO "anon";
GRANT ALL ON TABLE "public"."user_error_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."user_error_logs" TO "service_role";



GRANT ALL ON TABLE "public"."user_network_logs" TO "anon";
GRANT ALL ON TABLE "public"."user_network_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."user_network_logs" TO "service_role";



GRANT ALL ON TABLE "public"."user_onboarding_logs" TO "anon";
GRANT ALL ON TABLE "public"."user_onboarding_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."user_onboarding_logs" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "service_role";






























set check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.add_fefo_stock_emergency(p_store_id uuid, p_product_id uuid, p_qty numeric, p_expiration_date date, p_cash_register_id uuid, p_pin text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app', 'extensions', 'pg_temp'
AS $function$
declare
  v_emp employees;
  v_product products;
  v_batch_id uuid;
  v_on_hand numeric := 0;
begin
  set local row_security = off;

  -- 👤 Empleado actual
  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  if not v_emp.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  -- 🔐 PIN (si aplica)
  if v_emp.requieres_pin_cash_register = true then
    if p_pin is null or not app.verify_employee_pin(v_emp.id, p_pin) then
      raise exception 'INVALID_PIN';
    end if;
  end if;

  -- 📦 Producto
  select * into v_product
  from products
  where id = p_product_id
    and store_id = p_store_id;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  -- 🚫 Debe ser FEFO
  if v_product.has_expiration is not true then
    raise exception 'PRODUCT_NOT_FEFO';
  end if;

  -- 🚫 Cantidad inválida
  if p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  -- 🚫 Fecha requerida
  if p_expiration_date is null then
    raise exception 'EXPIRATION_REQUIRED';
  end if;

 -- 📊 Stock FEFO vigente (NO vencido)
select coalesce(sum(quantity), 0)
into v_on_hand
from product_batches
where store_id = p_store_id
  and product_id = p_product_id
  and expiration_date >= current_date;

-- 🚨 Emergencia SOLO si NO hay stock vigente
if v_on_hand > 0 then
  raise exception 'FEFO_EMERGENCY_ONLY_WHEN_OUT_OF_STOCK';
end if;


 insert into product_batches (
  store_id,
  product_id,
  expiration_date,
  quantity,
  created_by
)
values (
  p_store_id,
  p_product_id,
  p_expiration_date,
  p_qty,
  v_emp.id
)
on conflict (store_id, product_id, expiration_date)
do update set
  quantity = product_batches.quantity + excluded.quantity,
  updated_at = now()
returning id into v_batch_id;


  -- 🧾 Movimiento de entrada (EL TRIGGER actualiza stock_items)
  insert into stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    v_batch_id,
    'in',
    p_qty,
    'fefo_emergency',
    'cash_registers',
    p_cash_register_id,
    v_emp.id
  );

  return json_build_object(
    'batch_id', v_batch_id,
    'product_id', p_product_id,
    'quantity', p_qty,
    'expiration_date', p_expiration_date
  );
end;
$function$
;


  create policy "Allow authenticated users to delete product images"
  on "storage"."objects"
  as permissive
  for delete
  to authenticated
using ((bucket_id = 'product-images'::text));



  create policy "Allow authenticated users to read product images"
  on "storage"."objects"
  as permissive
  for select
  to authenticated
using ((bucket_id = 'product-images'::text));



  create policy "Allow authenticated users to update product images"
  on "storage"."objects"
  as permissive
  for update
  to authenticated
using ((bucket_id = 'product-images'::text));



  create policy "Allow authenticated users to upload product images"
  on "storage"."objects"
  as permissive
  for insert
  to authenticated
with check ((bucket_id = 'product-images'::text));



  create policy "Delete store logos"
  on "storage"."objects"
  as permissive
  for delete
  to authenticated
using ((bucket_id = 'store-logo'::text));



  create policy "Read store logos"
  on "storage"."objects"
  as permissive
  for select
  to authenticated
using ((bucket_id = 'store-logo'::text));



  create policy "Update store logos"
  on "storage"."objects"
  as permissive
  for update
  to authenticated
using ((bucket_id = 'store-logo'::text))
with check ((bucket_id = 'store-logo'::text));



  create policy "Upload store logos"
  on "storage"."objects"
  as permissive
  for insert
  to authenticated
with check ((bucket_id = 'store-logo'::text));



