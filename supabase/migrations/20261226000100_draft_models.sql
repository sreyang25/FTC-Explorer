-- A separate publisher endpoint keeps draft updates independent of the leaderboard.
begin;
create table public.draft_events (
    season integer not null check (season >= 2019),
    code text not null check (code ~ '^[A-Z0-9]{3,32}$'),
    level text not null check (level in ('entry', 'superQualifier', 'regional')),
    checked double precision not null check (checked > 0),
    captains integer check (captains in (2, 4, 6, 8)),
    sample jsonb check (jsonb_typeof(sample) = 'object' and sample ? 'code' and upper(sample->>'code') = code),
    check ((sample is null) = (captains is null)),
    primary key (season, code)
);

create table public.draft_models (
    season integer not null check (season >= 2019),
    level text not null check (level in ('entry', 'superQualifier', 'regional')),
    captains integer not null check (captains in (2, 4, 6, 8)),
    through date not null,
    published double precision not null default extract(epoch from statement_timestamp()),
    model jsonb not null check (model ? 'weights' and jsonb_typeof(model->'weights') = 'array'
        and model ? 'through' and (model->>'through')::date = through),
    primary key (season, level, captains, through, published)
);

alter table public.draft_events enable row level security;
alter table public.draft_models enable row level security;
revoke all on public.draft_events, public.draft_models from public, anon, authenticated;
grant select on public.draft_models to anon, authenticated;
create policy read_draft_models on public.draft_models
    for select to anon, authenticated using (true);

create function public.ftc_publish_drafts(
    p_season integer, p_offset integer default 0,
    p_events jsonb default null, p_models jsonb default null
) returns setof public.draft_events
language plpgsql security definer
set search_path = ''
as $$
declare
    token text := current_setting('request.headers', true)::jsonb ->> 'x-ftc-publisher';
begin
    if token is null or length(token) <> 64 or
       encode(sha256(convert_to(token, 'UTF8')), 'hex') is distinct from public.ftc_publisher_digest()
    then
        raise insufficient_privilege using message = 'Publisher token required';
    end if;

    if p_events is null and p_models is null then
        return query select * from public.draft_events where season = p_season
            order by code limit 50 offset p_offset;
    elsif p_events is not null and p_models is null then
        insert into public.draft_events (season, code, level, checked, captains, sample)
        select season, code, level, checked, captains, sample
        from jsonb_populate_recordset(null::public.draft_events, p_events)
        where season = p_season
        on conflict (season, code) do update set checked = excluded.checked,
            level = excluded.level, captains = excluded.captains, sample = excluded.sample;
        if not found then raise exception 'No valid draft checkpoints'; end if;
    elsif p_events is null and p_models is not null then
        -- Corrections create new versions with server timestamps. Historical
        -- readers can still retrieve the model available at a decision time.
        insert into public.draft_models (season, level, captains, through, model)
        select m.season, m.level, m.captains, m.through, m.model
        from jsonb_populate_recordset(null::public.draft_models, p_models) m
        where m.season = p_season and m.through <= current_date
          and m.model is distinct from (
              select old.model from public.draft_models old
              where (old.season, old.level, old.captains, old.through)
                  = (m.season, m.level, m.captains, m.through)
              order by old.published desc limit 1
          );
    else
        raise exception 'Invalid draft publisher request';
    end if;
end;
$$;
revoke all on function public.ftc_publish_drafts(integer, integer, jsonb, jsonb) from public, authenticated;
grant execute on function public.ftc_publish_drafts(integer, integer, jsonb, jsonb) to anon;
commit;
