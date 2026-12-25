-- Use the existing Supabase project. Only the publisher can read checkpoints
-- or write results. A single PostgREST upsert publishes all four lists together.
create table public.rating_events (
    season integer not null check (season >= 2019),
    code text not null,
    checked double precision not null,
    estimates jsonb not null check (jsonb_typeof(estimates) = 'object'),
    primary key (season, code)
);

create table public.world_rankings (
    season integer not null check (season >= 2019),
    metric text not null check (metric in ('np', 'auto', 'teleop', 'dpr')),
    published double precision not null,
    events integer not null check (events >= 0),
    rows jsonb not null check (jsonb_typeof(rows) = 'array'),
    primary key (season, metric)
);

alter table public.rating_events enable row level security;
alter table public.world_rankings enable row level security;
revoke all on public.rating_events, public.world_rankings from public, anon, authenticated;
grant select, insert, update on public.rating_events, public.world_rankings to service_role;
grant select on public.world_rankings to anon, authenticated;
create policy read_published_rankings on public.world_rankings
    for select to anon, authenticated using (true);
