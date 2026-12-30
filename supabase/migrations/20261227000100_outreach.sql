begin;
-- Immutable event versions keep earlier predictions reproducible after corrections.
create table public.outreach_history (
    id bigint generated always as identity primary key,
    fingerprint bytea unique not null,
    teams integer[] not null,
    body jsonb not null
);
create table public.outreach_runs (
    run uuid not null,
    season integer not null check (season between 2023 and 2026),
    code text not null,
    event_end date not null,
    history_id bigint not null references public.outreach_history,
    primary key (run,season,code)
);
create table public.outreach_models (
    run uuid not null,
    final boolean not null,
    through date not null,
    published double precision not null default extract(epoch from statement_timestamp()),
    model jsonb not null,
    primary key (run,final)
);
alter table public.outreach_history enable row level security;
alter table public.outreach_runs enable row level security;
alter table public.outreach_models enable row level security;
revoke all on public.outreach_history, public.outreach_runs, public.outreach_models from public, anon, authenticated;

create function public.ftc_publish_outreach(p_run uuid, p_history jsonb, p_models jsonb, p_count integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
    token text := current_setting('request.headers',true)::jsonb ->> 'x-ftc-publisher';
    last_day date;
    actual integer;
begin
    if token is null or length(token) <> 64 or
       encode(sha256(convert_to(token,'UTF8')), 'hex') is distinct from public.ftc_publisher_digest() then
        raise insufficient_privilege using message = 'Publisher token required';
    end if;
    if exists(select from public.outreach_models where run=p_run) then return; end if;
    insert into public.outreach_history(fingerprint,teams,body)
    select sha256(convert_to(e::text,'UTF8')),array(select jsonb_array_elements_text(e->'teams')::integer),e
    from jsonb_array_elements(p_history) e on conflict do nothing;
    insert into public.outreach_runs(run,season,code,event_end,history_id)
    select p_run,(e->>'season')::integer,e->>'code',(e->>'end')::date,h.id
    from jsonb_array_elements(p_history) e join public.outreach_history h
        on h.fingerprint=sha256(convert_to(e::text,'UTF8'))
    on conflict do nothing;
    if jsonb_array_length(p_models) > 0 then
        select count(*),max(event_end) into actual,last_day from public.outreach_runs where run=p_run;
        if actual is distinct from p_count or last_day > current_date then
            raise exception 'Incomplete or future outreach snapshot';
        end if;
        insert into public.outreach_models(run,final,through,model)
        select p_run,(m->>'final')::boolean,last_day,m from jsonb_array_elements(p_models) m
        where (m->>'version')::integer=1 and jsonb_array_length(m->'weights')=61;
        if not found then raise exception 'No compatible outreach models'; end if;
    end if;
end;
$$;

create function public.ftc_outreach(p_teams integer[],p_start date,p_final boolean,p_cutoff double precision)
returns table (model jsonb, through date, published double precision, history jsonb)
language sql stable security definer set search_path = '' as $$
    select m.model,m.through,m.published,coalesce((
        select jsonb_agg(h.body order by r.event_end,r.season,r.code)
        from public.outreach_runs r join public.outreach_history h on h.id=r.history_id
        where r.run=m.run and h.teams && p_teams and r.event_end<p_start
    ),'[]'::jsonb)
    from public.outreach_models m
    where m.final=p_final and m.through<p_start and m.published<p_cutoff
        and cardinality(p_teams) between 1 and 64
    order by m.through desc,m.published desc limit 1
$$;
revoke all on function public.ftc_publish_outreach(uuid,jsonb,jsonb,integer) from public, authenticated;
grant execute on function public.ftc_publish_outreach(uuid,jsonb,jsonb,integer) to anon;
revoke all on function public.ftc_outreach(integer[],date,boolean,double precision) from public;
grant execute on function public.ftc_outreach(integer[],date,boolean,double precision) to anon, authenticated;
commit;
