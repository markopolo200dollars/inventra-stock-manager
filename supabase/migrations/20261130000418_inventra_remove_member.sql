create or replace function private.remove_member(org_id uuid, target_user uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_org_admin(org_id) then raise exception 'Administrator access required'; end if;
  if target_user=auth.uid() then raise exception 'Use another administrator to remove your account'; end if;
  if (select count(*) from public.memberships where organization_id=org_id and role='admin') <= 1
     and exists(select 1 from public.memberships where organization_id=org_id and user_id=target_user and role='admin') then
    raise exception 'The last administrator cannot be removed';
  end if;
  delete from public.memberships where organization_id=org_id and user_id=target_user;
  if not found then raise exception 'Member not found'; end if;
end $$;
revoke all on function private.remove_member(uuid,uuid) from public;
grant execute on function private.remove_member(uuid,uuid) to authenticated;

create or replace function public.remove_member(org_id uuid,target_user uuid)
returns void language sql security invoker set search_path = '' as $$
  select private.remove_member($1,$2);
$$;
revoke all on function public.remove_member(uuid,uuid) from public, anon;
grant execute on function public.remove_member(uuid,uuid) to authenticated;

