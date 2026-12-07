-- FreeFlow session feedback, rolling visitor credentials, and Owner-only review visibility.
create table if not exists private.yt_freeflow_guest_visits(
 guest_id uuid not null references public.yt_freeflow_guests(id) on delete cascade,
 session_id uuid not null references public.yt_freeflow_sessions(id) on delete cascade,
 joined_at timestamptz not null default clock_timestamp(),
 primary key(guest_id,session_id)
);
alter table private.yt_freeflow_guest_visits enable row level security;
revoke all on private.yt_freeflow_guest_visits from public,anon,authenticated;

create function private.yt_ff_guest_visit_after_insert() returns trigger
language plpgsql security definer set search_path='' as $$
declare had_prior boolean; inserted_rows integer;
begin
 if new.guest_id is null then return new;end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-guest-expiry:'||new.guest_id::text,0));
 select exists(
  select 1 from public.yt_freeflow_members m
  join public.yt_freeflow_sessions s on s.id=m.session_id
  join public.yt_member_orders o on o.id=s.order_id
  where m.guest_id=new.guest_id and m.id<>new.id and s.starts_at<=clock_timestamp()
   and o.status not in('cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund
 ) into had_prior;
 insert into private.yt_freeflow_guest_visits(guest_id,session_id)
 values(new.guest_id,new.session_id) on conflict do nothing;
 get diagnostics inserted_rows=row_count;
 if inserted_rows>0 and had_prior then
  update public.yt_freeflow_guests
   set expires_at=expires_at+interval '10 days'
   where id=new.guest_id and expires_at>clock_timestamp();
 end if;
 return new;
end $$;
revoke all on function private.yt_ff_guest_visit_after_insert() from public,anon,authenticated;
drop trigger if exists yt_ff_guest_visit_after_insert on public.yt_freeflow_members;
create trigger yt_ff_guest_visit_after_insert after insert on public.yt_freeflow_members
for each row execute function private.yt_ff_guest_visit_after_insert();

create table public.yt_freeflow_session_reviews(
 id uuid primary key default gen_random_uuid(),
 member_id uuid not null references public.yt_freeflow_members(id) on delete cascade,
 session_id uuid not null references public.yt_freeflow_sessions(id) on delete cascade,
 rating smallint not null check(rating between 1 and 5),
 tags text[] not null default '{}',
 comment text not null default '' check(char_length(comment)<=500),
 phone text check(phone is null or char_length(phone)<=24),
 contact_consent boolean not null default false,
 submitted_at timestamptz not null default clock_timestamp(),
 updated_at timestamptz not null default clock_timestamp(),
 edit_until timestamptz not null,
 unique(member_id),
 check(cardinality(tags)<=5),
 check(phone is null or contact_consent)
);
create index yt_freeflow_session_reviews_session on public.yt_freeflow_session_reviews(session_id,submitted_at desc);
alter table public.yt_freeflow_session_reviews enable row level security;
revoke all on public.yt_freeflow_session_reviews from public,anon,authenticated;

create function private.yt_ff_review_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 out_json jsonb;
 v_member_id uuid;
 v_session_id uuid;
 v_session_start timestamptz;
 v_rating smallint;
 v_tags text[];
 v_comment text;
 v_phone text;
 v_consent boolean;
 v_edit_until timestamptz;
 existing public.yt_freeflow_session_reviews%rowtype;
begin
 if p_actor is null then raise exception 'not_authenticated';end if;
 if p_action='list' then
  select coalesce(jsonb_agg(jsonb_build_object(
   'member_id',m.id,'session_id',s.id,'session_name',menu.name,'table_label',s.table_label,
   'starts_at',s.starts_at,'ends_at',s.ends_at,
   'review',case when r.id is null then null else jsonb_build_object(
    'id',r.id,'rating',r.rating,'tags',to_jsonb(r.tags),'comment',r.comment,'phone',r.phone,
    'contact_consent',r.contact_consent,'submitted_at',r.submitted_at,'updated_at',r.updated_at,'edit_until',r.edit_until) end
  ) order by s.starts_at desc),'[]'::jsonb) into out_json
  from public.yt_freeflow_members m
  join public.yt_freeflow_sessions s on s.id=m.session_id
  join public.yt_member_orders o on o.id=s.order_id
  left join public.yt_freeflow_menus menu on menu.id=s.menu_id
  left join public.yt_freeflow_session_reviews r on r.member_id=m.id
  where ((p_guest and m.guest_id=p_actor) or (not p_guest and m.customer_id=p_actor))
   and s.starts_at<=clock_timestamp() and s.starts_at+interval '10 days'>clock_timestamp()
   and o.status not in('cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund;
  return out_json;
 elsif p_action<>'submit' then raise exception 'invalid_review_action';end if;

 if coalesce(p_data->>'member_id','') !~* '^[0-9a-f-]{36}$' then raise exception 'freeflow_review_unavailable';end if;
 v_member_id:=(p_data->>'member_id')::uuid;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-review:'||v_member_id::text,0));
 select m.id,s.id,s.starts_at into v_member_id,v_session_id,v_session_start
 from public.yt_freeflow_members m
 join public.yt_freeflow_sessions s on s.id=m.session_id
 join public.yt_member_orders o on o.id=s.order_id
 where m.id=v_member_id
  and ((p_guest and m.guest_id=p_actor) or (not p_guest and m.customer_id=p_actor))
  and o.status not in('cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund
 for update of m,s;
 if not found or v_session_start>clock_timestamp() then raise exception 'freeflow_review_unavailable';end if;

 if coalesce(p_data->>'rating','') !~ '^[1-5]$' then raise exception 'invalid_review_rating';end if;
 v_rating:=(p_data->>'rating')::smallint;
 if coalesce(jsonb_typeof(p_data->'tags'),'array')<>'array' then raise exception 'invalid_review_tags';end if;
 select coalesce(array_agg(value),'{}'::text[]) into v_tags
 from jsonb_array_elements_text(coalesce(p_data->'tags','[]'::jsonb)) t(value);
 if exists(select 1 from unnest(v_tags) as tag(value) where tag.value not in('饮品品质','等候时间','服务体验','环境氛围','其他')) then raise exception 'invalid_review_tags';end if;
 v_comment:=btrim(coalesce(p_data->>'comment',''));
 if char_length(v_comment)>500 then raise exception 'review_comment_too_long';end if;
 v_phone:=nullif(btrim(coalesce(p_data->>'phone','')),'');
 v_consent:=coalesce((p_data->>'contact_consent')::boolean,false);
 if v_phone is not null and v_phone !~ '^([+])?[0-9][0-9 -]{6,18}[0-9]$' then raise exception 'invalid_review_phone';end if;
 if (v_phone is not null) is distinct from v_consent then raise exception 'review_contact_consent_required';end if;

 select * into existing from public.yt_freeflow_session_reviews where yt_freeflow_session_reviews.member_id=v_member_id for update;
 if found then
  if clock_timestamp()>existing.edit_until then raise exception 'review_locked';end if;
  update public.yt_freeflow_session_reviews set rating=v_rating,tags=v_tags,comment=v_comment,
   phone=v_phone,contact_consent=v_consent,updated_at=clock_timestamp()
   where id=existing.id returning edit_until into v_edit_until;
 else
  if clock_timestamp()>=v_session_start+interval '10 days' then raise exception 'freeflow_review_expired';end if;
  v_edit_until:=clock_timestamp()+interval '24 hours';
  insert into public.yt_freeflow_session_reviews(member_id,session_id,rating,tags,comment,phone,contact_consent,edit_until)
  values(v_member_id,v_session_id,v_rating,v_tags,v_comment,v_phone,v_consent,v_edit_until);
 end if;
 return jsonb_build_object('saved',true,'edit_until',v_edit_until);
end $$;
revoke all on function private.yt_ff_review_core(uuid,boolean,text,jsonb) from public,anon,authenticated;

create function public.yt_freeflow_review(p_action text,p_data jsonb default '{}')
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not coalesce(private.yt_play_customer(),false) then raise exception 'customer_only';end if;
 return private.yt_ff_review_core(auth.uid(),false,p_action,coalesce(p_data,'{}'::jsonb));
end $$;
revoke all on function public.yt_freeflow_review(text,jsonb) from public,anon,authenticated;
grant execute on function public.yt_freeflow_review(text,jsonb) to authenticated;

create function public.yt_freeflow_guest_review(p_action text,p_credential uuid,p_data jsonb default '{}')
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid;
begin
 if p_credential is null then raise exception 'guest_token_invalid';end if;
 select g.id into actor from public.yt_freeflow_guests g
 where g.token_hash=private.yt_play_hash(p_credential) and g.expires_at>clock_timestamp()
  and g.imported_customer_id is null;
 if not found then raise exception 'guest_token_invalid';end if;
 return private.yt_ff_review_core(actor,true,p_action,coalesce(p_data,'{}'::jsonb));
end $$;
revoke all on function public.yt_freeflow_guest_review(text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.yt_freeflow_guest_review(text,uuid,jsonb) to anon,authenticated;

alter function private.yt_freeflow_core(uuid,boolean,text,jsonb)
 rename to yt_freeflow_core_before_feedback;

create function private.yt_freeflow_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;sessions jsonb;
begin
 result:=private.yt_freeflow_core_before_feedback(p_actor,p_guest,p_action,p_data);
 if p_action='manage' then
  select coalesce(jsonb_agg(s.value||jsonb_build_object(
   'members',coalesce((
    select jsonb_agg(m.value||jsonb_build_object(
     'browser_info',coalesce(b.browser_info,'{}'::jsonb),
     'browser_info_at',b.browser_info_at,
     'participation_count',case
      when b.guest_id is not null and exists(select 1 from public.yt_freeflow_guests g where g.id=b.guest_id and g.expires_at<=clock_timestamp()) then null
      else (select count(distinct hs.id)
       from public.yt_freeflow_members hm
       join public.yt_freeflow_sessions hs on hs.id=hm.session_id
       join public.yt_member_orders ho on ho.id=hs.order_id
       where ((b.guest_id is not null and hm.guest_id=b.guest_id) or (b.guest_id is null and b.customer_id is not null and hm.customer_id=b.customer_id))
        and hs.starts_at<=clock_timestamp()
        and ho.status not in('cancelled','refunded') and ho.payment_status<>'refunded' and not ho.cancel_after_refund) end
    ) order by m.ord)
    from jsonb_array_elements(coalesce(s.value->'members','[]'::jsonb)) with ordinality m(value,ord)
    left join public.yt_freeflow_members b on b.id=(m.value->>'id')::uuid
   ),'[]'::jsonb),
   'reviews',case when private.yt_work_owner() then coalesce((
    select jsonb_agg(jsonb_build_object(
     'reviewer',coalesce(nullif(btrim(p.display_name),''),case when m.guest_id is not null then '访客 '||upper(right(m.id::text,4)) else '会员' end),
     'rating',r.rating,'tags',to_jsonb(r.tags),'comment',r.comment,
     'phone',case when r.contact_consent then r.phone end,'contact_consent',r.contact_consent,
     'submitted_at',r.submitted_at,'updated_at',r.updated_at,'edit_until',r.edit_until
    ) order by r.submitted_at desc)
    from public.yt_freeflow_session_reviews r
    join public.yt_freeflow_members m on m.id=r.member_id
    left join public.profiles p on p.id=m.customer_id
    where r.session_id=(s.value->>'id')::uuid
   ),'[]'::jsonb ) else null end
  ) order by s.ord),'[]'::jsonb) into sessions
  from jsonb_array_elements(coalesce(result->'sessions','[]'::jsonb)) with ordinality s(value,ord);
  result:=jsonb_set(result,'{sessions}',sessions,true);
 end if;
 return result;
end $$;
revoke all on function private.yt_freeflow_core(uuid,boolean,text,jsonb) from public,anon,authenticated;
