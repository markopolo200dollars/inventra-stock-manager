-- Inventra multi-tenant inventory core. Apply through Supabase migrations.
create extension if not exists pgcrypto;
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 2 and 120),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);
create table public.memberships (
  organization_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('admin','employee')),
  created_at timestamptz not null default now(),
  primary key (organization_id,user_id)
);
create table public.suppliers (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations(id) on delete cascade,
  name text not null, contact_name text, email text, phone text, notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (organization_id,name)
);
create table public.products (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations(id) on delete cascade,
  sku text not null, name text not null, category text not null default '', description text not null default '',
  quantity integer not null default 0 check (quantity >= 0), reorder_level integer not null default 0 check (reorder_level >= 0),
  cost_price numeric(14,2) not null default 0 check (cost_price >= 0), sale_price numeric(14,2) not null default 0 check (sale_price >= 0),
  supplier_id uuid references public.suppliers(id) on delete set null, barcode text, active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (organization_id,sku)
);
create table public.sales (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations(id) on delete cascade,
  reference text not null, customer_name text not null default '', status text not null default 'paid' check (status in ('paid','pending','void')),
  total numeric(14,2) not null default 0, recorded_by uuid not null references auth.users(id), created_at timestamptz not null default now(),
  unique (organization_id,reference)
);
create table public.sale_items (
  id uuid primary key default gen_random_uuid(), sale_id uuid not null references public.sales(id) on delete cascade,
  product_id uuid not null references public.products(id), quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0), line_total numeric(14,2) generated always as (quantity*unit_price) stored
);
create table public.purchases (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations(id) on delete cascade,
  reference text not null, supplier_id uuid references public.suppliers(id) on delete set null,
  status text not null default 'received' check (status in ('received','pending','void')),
  total numeric(14,2) not null default 0, recorded_by uuid not null references auth.users(id), created_at timestamptz not null default now(),
  unique (organization_id,reference)
);
create table public.purchase_items (
  id uuid primary key default gen_random_uuid(), purchase_id uuid not null references public.purchases(id) on delete cascade,
  product_id uuid not null references public.products(id), quantity integer not null check (quantity > 0),
  unit_cost numeric(14,2) not null check (unit_cost >= 0), line_total numeric(14,2) generated always as (quantity*unit_cost) stored
);
create table public.stock_movements (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations(id) on delete cascade,
  product_id uuid not null references public.products(id), movement_type text not null check (movement_type in ('sale','purchase','adjustment')),
  quantity_delta integer not null check (quantity_delta <> 0), reference_id uuid, note text not null default '',
  recorded_by uuid not null references auth.users(id), created_at timestamptz not null default now()
);
create index products_org_name_idx on public.products(organization_id,name);
create index products_org_stock_idx on public.products(organization_id,quantity,reorder_level);
create index sales_org_created_idx on public.sales(organization_id,created_at desc);
create index purchases_org_created_idx on public.purchases(organization_id,created_at desc);
create index movements_org_created_idx on public.stock_movements(organization_id,created_at desc);

create or replace function private.is_org_member(target uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.memberships m where m.organization_id=target and m.user_id=auth.uid());
$$;
create or replace function private.is_org_admin(target uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.memberships m where m.organization_id=target and m.user_id=auth.uid() and m.role='admin');
$$;
revoke all on function private.is_org_member(uuid) from public;
revoke all on function private.is_org_admin(uuid) from public;
grant execute on function private.is_org_member(uuid) to authenticated;
grant execute on function private.is_org_admin(uuid) to authenticated;

-- Each owner creates a business after email verification; staff join only through an admin invitation.
create or replace function private.create_business(business_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if length(trim(business_name)) < 2 or length(trim(business_name)) > 120 then raise exception 'Business name must be 2–120 characters'; end if;
  insert into public.organizations(name,created_by) values(trim(business_name),auth.uid()) returning id into new_id;
  insert into public.memberships(organization_id,user_id,role) values(new_id,auth.uid(),'admin');
  return new_id;
end $$;
revoke all on function private.create_business(text) from public;
grant execute on function private.create_business(text) to authenticated;

-- Sales and purchases are atomic: movement, transaction, line, and quantity change commit together.
create or replace function private.record_sale(org_id uuid, customer text, product_id uuid, qty integer, price numeric default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare p public.products%rowtype; sale_id uuid; unit_price numeric; ref text;
begin
  if not private.is_org_member(org_id) then raise exception 'Business membership required'; end if;
  if qty is null or qty < 1 then raise exception 'Quantity must be positive'; end if;
  select * into p from public.products where id=product_id and organization_id=org_id and active for update;
  if not found then raise exception 'Product not found'; end if;
  if p.quantity < qty then raise exception 'Only % units are in stock',p.quantity; end if;
  unit_price:=coalesce(price,p.sale_price); if unit_price < 0 then raise exception 'Invalid price'; end if;
  ref:='S-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
  insert into public.sales(organization_id,reference,customer_name,total,recorded_by) values(org_id,ref,coalesce(customer,''),qty*unit_price,auth.uid()) returning id into sale_id;
  insert into public.sale_items(sale_id,product_id,quantity,unit_price) values(sale_id,p.id,qty,unit_price);
  update public.products set quantity=quantity-qty,updated_at=now() where id=p.id;
  insert into public.stock_movements(organization_id,product_id,movement_type,quantity_delta,reference_id,recorded_by)
    values(org_id,p.id,'sale',-qty,sale_id,auth.uid());
  return sale_id;
end $$;
create or replace function private.record_purchase(org_id uuid, supplier uuid, product_id uuid, qty integer, cost numeric default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare p public.products%rowtype; purchase_id uuid; unit_cost numeric; ref text;
begin
  if not private.is_org_member(org_id) then raise exception 'Business membership required'; end if;
  if qty is null or qty < 1 then raise exception 'Quantity must be positive'; end if;
  select * into p from public.products where id=product_id and organization_id=org_id and active for update;
  if not found then raise exception 'Product not found'; end if;
  if supplier is not null and not exists(select 1 from public.suppliers where id=supplier and organization_id=org_id) then raise exception 'Supplier not found'; end if;
  unit_cost:=coalesce(cost,p.cost_price); if unit_cost < 0 then raise exception 'Invalid cost'; end if;
  ref:='P-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
  insert into public.purchases(organization_id,reference,supplier_id,total,recorded_by) values(org_id,ref,supplier,qty*unit_cost,auth.uid()) returning id into purchase_id;
  insert into public.purchase_items(purchase_id,product_id,quantity,unit_cost) values(purchase_id,p.id,qty,unit_cost);
  update public.products set quantity=quantity+qty,updated_at=now() where id=p.id;
  insert into public.stock_movements(organization_id,product_id,movement_type,quantity_delta,reference_id,recorded_by)
    values(org_id,p.id,'purchase',qty,purchase_id,auth.uid());
  return purchase_id;
end $$;
revoke all on function private.record_sale(uuid,text,uuid,integer,numeric) from public;
revoke all on function private.record_purchase(uuid,uuid,uuid,integer,numeric) from public;
grant execute on function private.record_sale(uuid,text,uuid,integer,numeric) to authenticated;
grant execute on function private.record_purchase(uuid,uuid,uuid,integer,numeric) to authenticated;

-- A member can change a role only when they are an admin; the final admin cannot be demoted.
create or replace function private.change_member_role(org_id uuid,target_user uuid,new_role text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_org_admin(org_id) then raise exception 'Administrator access required'; end if;
  if new_role not in ('admin','employee') then raise exception 'Invalid role'; end if;
  if target_user=auth.uid() and new_role='employee' and (select count(*) from public.memberships where organization_id=org_id and role='admin') <= 1 then raise exception 'The last administrator cannot be demoted'; end if;
  update public.memberships set role=new_role where organization_id=org_id and user_id=target_user;
  if not found then raise exception 'Member not found'; end if;
end $$;
revoke all on function private.change_member_role(uuid,uuid,text) from public;
grant execute on function private.change_member_role(uuid,uuid,text) to authenticated;

alter table public.organizations enable row level security;
alter table public.memberships enable row level security;
alter table public.suppliers enable row level security;
alter table public.products enable row level security;
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
alter table public.purchases enable row level security;
alter table public.purchase_items enable row level security;
alter table public.stock_movements enable row level security;
create policy org_read on public.organizations for select to authenticated using (private.is_org_member(id));
create policy org_update on public.organizations for update to authenticated using (private.is_org_admin(id)) with check (private.is_org_admin(id));
create policy members_read on public.memberships for select to authenticated using (user_id=auth.uid() or private.is_org_admin(organization_id));
create policy suppliers_read on public.suppliers for select to authenticated using (private.is_org_member(organization_id));
create policy suppliers_admin_write on public.suppliers for all to authenticated using (private.is_org_admin(organization_id)) with check (private.is_org_admin(organization_id));
create policy products_read on public.products for select to authenticated using (private.is_org_member(organization_id));
create policy products_admin_insert on public.products for insert to authenticated with check (private.is_org_admin(organization_id));
create policy products_admin_update on public.products for update to authenticated using (private.is_org_admin(organization_id)) with check (private.is_org_admin(organization_id));
create policy products_admin_delete on public.products for delete to authenticated using (private.is_org_admin(organization_id));
create policy sales_read on public.sales for select to authenticated using (private.is_org_member(organization_id));
create policy sale_items_read on public.sale_items for select to authenticated using (exists(select 1 from public.sales s where s.id=sale_id and private.is_org_member(s.organization_id)));
create policy purchases_read on public.purchases for select to authenticated using (private.is_org_member(organization_id));
create policy purchase_items_read on public.purchase_items for select to authenticated using (exists(select 1 from public.purchases p where p.id=purchase_id and private.is_org_member(p.organization_id)));
create policy movements_read on public.stock_movements for select to authenticated using (private.is_org_member(organization_id));

-- Only the controlled functions can change on-hand quantities. Direct product edits
-- cannot skip the movement ledger; a stock count adjustment is admin-only.
revoke insert, update, delete on public.products from authenticated;
grant insert (organization_id,sku,name,category,description,reorder_level,cost_price,sale_price,supplier_id,barcode,active)
  on public.products to authenticated;
grant update (sku,name,category,description,reorder_level,cost_price,sale_price,supplier_id,barcode,active,updated_at)
  on public.products to authenticated;
grant delete on public.products to authenticated;
create or replace function private.adjust_stock(org_id uuid, target_product uuid, delta integer, reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare p public.products%rowtype;
begin
  if not private.is_org_admin(org_id) then raise exception 'Administrator access required'; end if;
  if delta is null or delta=0 then raise exception 'Adjustment must change stock'; end if;
  select * into p from public.products where id=target_product and organization_id=org_id and active for update;
  if not found then raise exception 'Product not found'; end if;
  if p.quantity+delta < 0 then raise exception 'Stock cannot be negative'; end if;
  update public.products set quantity=quantity+delta,updated_at=now() where id=target_product;
  insert into public.stock_movements(organization_id,product_id,movement_type,quantity_delta,note,recorded_by)
    values(org_id,target_product,'adjustment',delta,coalesce(reason,''),auth.uid());
end $$;
revoke all on function private.adjust_stock(uuid,uuid,integer,text) from public;
grant execute on function private.adjust_stock(uuid,uuid,integer,text) to authenticated;

-- Public RPC wrappers stay SECURITY INVOKER; privileged implementation stays in the non-exposed private schema.
create or replace function public.create_business(business_name text) returns uuid
language sql security invoker set search_path = '' as $$ select private.create_business($1); $$;
create or replace function public.record_sale(org_id uuid, customer text, product_id uuid, qty integer, price numeric default null) returns uuid
language sql security invoker set search_path = '' as $$ select private.record_sale($1,$2,$3,$4,$5); $$;
create or replace function public.record_purchase(org_id uuid, supplier uuid, product_id uuid, qty integer, cost numeric default null) returns uuid
language sql security invoker set search_path = '' as $$ select private.record_purchase($1,$2,$3,$4,$5); $$;
create or replace function public.change_member_role(org_id uuid,target_user uuid,new_role text) returns void
language sql security invoker set search_path = '' as $$ select private.change_member_role($1,$2,$3); $$;
create or replace function public.adjust_stock(org_id uuid, target_product uuid, delta integer, reason text) returns void
language sql security invoker set search_path = '' as $$ select private.adjust_stock($1,$2,$3,$4); $$;
revoke all on function public.create_business(text) from public, anon;
revoke all on function public.record_sale(uuid,text,uuid,integer,numeric) from public, anon;
revoke all on function public.record_purchase(uuid,uuid,uuid,integer,numeric) from public, anon;
revoke all on function public.change_member_role(uuid,uuid,text) from public, anon;
revoke all on function public.adjust_stock(uuid,uuid,integer,text) from public, anon;
grant execute on function public.create_business(text) to authenticated;
grant execute on function public.record_sale(uuid,text,uuid,integer,numeric) to authenticated;
grant execute on function public.record_purchase(uuid,uuid,uuid,integer,numeric) to authenticated;
grant execute on function public.change_member_role(uuid,uuid,text) to authenticated;
grant execute on function public.adjust_stock(uuid,uuid,integer,text) to authenticated;
grant select on all tables in schema public to authenticated;
grant insert,update,delete on public.suppliers to authenticated;
grant update (name) on public.organizations to authenticated;
create or replace function private.check_product_supplier_scope() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.supplier_id is not null and not exists(select 1 from public.suppliers s where s.id=new.supplier_id and s.organization_id=new.organization_id) then
    raise exception 'Supplier must belong to the same business';
  end if;
  return new;
end $$;
revoke all on function private.check_product_supplier_scope() from public, anon, authenticated;
create trigger products_supplier_scope before insert or update of supplier_id,organization_id on public.products for each row execute function private.check_product_supplier_scope();
