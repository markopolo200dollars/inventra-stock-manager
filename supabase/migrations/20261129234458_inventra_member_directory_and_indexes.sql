alter table public.memberships add column if not exists email text;

create index if not exists memberships_user_id_idx on public.memberships(user_id);
create index if not exists organizations_created_by_idx on public.organizations(created_by);
create index if not exists products_supplier_id_idx on public.products(supplier_id);
create index if not exists sales_recorded_by_idx on public.sales(recorded_by);
create index if not exists sale_items_sale_id_idx on public.sale_items(sale_id);
create index if not exists sale_items_product_id_idx on public.sale_items(product_id);
create index if not exists purchases_supplier_id_idx on public.purchases(supplier_id);
create index if not exists purchases_recorded_by_idx on public.purchases(recorded_by);
create index if not exists purchase_items_purchase_id_idx on public.purchase_items(purchase_id);
create index if not exists purchase_items_product_id_idx on public.purchase_items(product_id);
create index if not exists stock_movements_product_id_idx on public.stock_movements(product_id);
create index if not exists stock_movements_recorded_by_idx on public.stock_movements(recorded_by);

drop policy if exists suppliers_admin_write on public.suppliers;
create policy suppliers_admin_insert on public.suppliers for insert to authenticated
  with check (private.is_org_admin(organization_id));
create policy suppliers_admin_update on public.suppliers for update to authenticated
  using (private.is_org_admin(organization_id)) with check (private.is_org_admin(organization_id));
create policy suppliers_admin_delete on public.suppliers for delete to authenticated
  using (private.is_org_admin(organization_id));

drop policy if exists members_read on public.memberships;
create policy members_read on public.memberships for select to authenticated
  using (user_id=(select auth.uid()) or (select private.is_org_admin(organization_id)));

