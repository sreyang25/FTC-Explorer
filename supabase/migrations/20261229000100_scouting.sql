-- Private rows never pass through the public REST table interface.
create schema if not exists scouting;
revoke all on schema scouting from public, anon, authenticated;

create table scouting.spaces (
  id uuid primary key default gen_random_uuid(),
  team integer not null check (team between 1 and 99999),
  owner_id uuid not null references auth.users(id) on delete cascade,
  invite text unique not null default replace(gen_random_uuid()::text,'-',''),
  verified boolean not null default false,
  unique (owner_id, team)
);
-- Only an operator who has checked the team's identity can mark a space verified.
create unique index one_verified_space on scouting.spaces(team) where verified;
create table scouting.members (
  space uuid references scouting.spaces on delete cascade,
  account uuid references auth.users(id) on delete cascade,
  primary key(space,account)
);
create table scouting.entries (
  id uuid primary key,
  author uuid not null references auth.users(id) on delete cascade,
  space uuid references scouting.spaces on delete cascade,
  season integer not null, event text not null, match text not null,
  team integer not null, revision integer not null check(revision > 0),
  facts jsonb not null check(jsonb_typeof(facts)='object'),
  publish boolean not null, withdrawn boolean not null,
  verdict text not null check(verdict in ('Pending','Checked','Rejected')),
  played text, updated timestamptz not null default now()
);
create index report_lookup on scouting.entries(season, team, event, match);
create index report_workspace on scouting.entries(space, updated);
create index report_limit on scouting.entries(author, updated);
create table scouting.reviews (
  season integer, event text, match text, team integer, capability text,
  value text, played text not null, source text not null, reviewed timestamptz default now(),
  primary key(season,event,match,team,capability)
);
alter table scouting.spaces enable row level security;
alter table scouting.members enable row level security;
alter table scouting.entries enable row level security;
alter table scouting.reviews enable row level security;

create function public.scout_workspace(action text, number integer, invite text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid(); w scouting.spaces;
begin
  if u is null then raise exception 'Authentication required'; end if;
  if action = 'create' then
    insert into scouting.spaces(team,owner_id) values(number,u)
      on conflict(owner_id,team) do update set team=excluded.team returning * into w;
  elsif action = 'join' then
    select * into w from scouting.spaces s where s.team=number and s.invite=$3;
  elsif action = 'rotate' then
    update scouting.spaces s set invite=replace(gen_random_uuid()::text,'-','')
      where s.owner_id=u and s.team=number returning * into w;
  end if;
  if w.id is null then raise exception 'Invalid workspace'; end if;
  insert into scouting.members values(w.id,u) on conflict do nothing;
  return jsonb_build_object('id',w.id,'team',w.team,'owner',w.owner_id=u,'verified',w.verified,
    'code',case when w.owner_id=u then w.invite end);
end $$;

create function public.scout_reports(space uuid)
returns table(id uuid,season integer,event text,match text,team integer,facts jsonb,epoch double precision)
language sql security definer stable set search_path = '' as $$
  select r.id,r.season,r.event,r.match,r.team,r.facts,extract(epoch from r.updated)::double precision
  from scouting.entries r join scouting.members m on m.space=r.space
  where m.account=auth.uid() and r.space=$1 and not r.withdrawn and r.verdict <> 'Rejected'
  order by r.updated desc
$$;

-- Only the validating function's service account can submit. A tombstone beats a late retry.
create function public.scout_record(actor uuid, item jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  w uuid := (item->>'workspace')::uuid;
  k uuid := (item->>'id')::uuid;
  previous scouting.entries;
  saved scouting.entries;
  rev integer := (item->>'revision')::integer;
  gone boolean := (item->>'withdrawn')::boolean;
begin
  perform pg_advisory_xact_lock(hashtextextended(actor::text,0));
  if w is not null and not exists(select 1 from scouting.members where space=w and account=actor)
    then raise exception 'Not a member'; end if;
  select * into previous from scouting.entries where id=k for update;
  if previous.id is not null and previous.author<>actor then raise exception 'Invalid report'; end if;
  if not gone and (select count(*) from scouting.entries where author=actor and updated>now()-interval '1 minute')>=90
    then raise exception 'Retry later'; end if;
  insert into scouting.entries as old(id,author,space,season,event,match,team,revision,facts,publish,withdrawn,verdict,played)
    values(k,actor,w,(item->>'season')::integer,item->>'event',item->>'match',(item->>'team')::integer,
      rev,case when gone then '{}'::jsonb else item->'facts' end,
      (item->>'publish')::boolean and not gone,gone,item->>'verdict',item->>'played')
    on conflict(id) do update set revision=excluded.revision,facts=excluded.facts,publish=excluded.publish,
      withdrawn=excluded.withdrawn,verdict=excluded.verdict,played=excluded.played,updated=now()
    where old.author=actor and not old.withdrawn and
      (old.season,old.event,old.match,old.team)=(excluded.season,excluded.event,excluded.match,excluded.team)
      and (excluded.revision>old.revision or (old.verdict='Pending' and excluded.revision=old.revision))
    returning * into saved;
  if saved.id is null then
    if previous.id is null then raise exception 'Invalid report'; end if;
    saved := previous;
  end if;
  return jsonb_build_object('status',case when saved.withdrawn then 'Withdrawn'
    when not saved.publish then 'Private'
    when saved.verdict='Checked' then 'Checked · awaiting corroboration' else saved.verdict end,
    'retry',saved.verdict='Pending' and not saved.withdrawn and saved.publish);
end $$;

-- Quality feedback only uses explicit reviews, never agreement with the crowd.
-- One reviewed fact per author/match contributes at most one point.
create view scouting.reliability as
with seen as (
  select e.author,e.season,e.event,e.match,e.team,r.capability,
         bool_and(e.facts->>r.capability = r.value) as agreed
    from scouting.entries e join scouting.reviews r using(season,event,match,team)
    where r.value is not null and e.publish and not e.withdrawn and e.facts ? r.capability
    group by e.author,e.season,e.event,e.match,e.team,r.capability
)
select author,count(*) as reviewed,count(*) filter(where agreed) as correct
  from seen group by author;

-- A service-only queue for checking prior reports against corrections from FIRST.
create function public.scout_recheck_queue()
returns table(id uuid,revision integer,season integer,event text,match text,team integer,facts jsonb)
language sql security definer stable set search_path = '' as $$
  select r.id,r.revision,r.season,r.event,r.match,r.team,r.facts from scouting.entries r
  where r.publish and not r.withdrawn and r.updated < now() - case
      when r.verdict='Pending' then interval '15 minutes' else interval '3 days' end
  order by r.updated limit 20
$$;
create function public.scout_recheck(key_id uuid, expected_revision integer, decision text, started text)
returns void language sql security definer set search_path = '' as $$
  update scouting.entries e set verdict=decision,played=started,updated=now()
   where e.id=key_id and e.revision=expected_revision and e.publish and not e.withdrawn
$$;
revoke all on function public.scout_recheck_queue(),public.scout_recheck(uuid,integer,text,text)
  from public,anon,authenticated;
grant execute on function public.scout_recheck_queue(),public.scout_recheck(uuid,integer,text,text) to service_role;

-- Count independent verified teams, never raw votes. Do not count self-reports or a single
-- person using several workspaces. One conflicting verified observation hides the claim.
create function public.scout_intelligence(year integer, robots integer[])
returns table(season integer,team integer,event text,match text,capability text,value text,
              status text,sources integer,played text)
language sql stable security definer set search_path = '' as $$
  with votes as (
    select e.season,e.team,e.event,e.match,f.key as capability,min(f.value) as value,
      count(distinct s.team)::int as sources,max(e.played) as played
    from scouting.entries e join scouting.spaces s on e.space=s.id
      left join scouting.reliability reliability on reliability.author=e.author
      cross join lateral jsonb_each_text(e.facts) f
    where e.season=$1 and e.team=any($2) and cardinality($2)<=512
      and e.publish and not e.withdrawn and e.verdict='Checked'
      and s.verified and s.team<>e.team
      and (coalesce(reliability.reviewed,0)<10 or reliability.correct * 5 >= reliability.reviewed * 4)
    group by e.season,e.team,e.event,e.match,f.key
    having count(distinct f.value)=1 and count(distinct s.team)>=2 and count(distinct e.author)>=2
      and count(distinct s.owner_id)>=2
  )
  select v.season,v.team,v.event,v.match,v.capability,v.value,'Corroborated',v.sources,v.played
    from votes v where not exists (
      select 1 from scouting.reviews r where (r.season,r.team,r.event,r.match,r.capability)=
        (v.season,v.team,v.event,v.match,v.capability))
  union all
  select r.season,r.team,r.event,r.match,r.capability,r.value,'Verified',1,r.played
    from scouting.reviews r where r.season=$1 and r.team=any($2) and cardinality($2)<=512 and r.value is not null
$$;
revoke all on function public.scout_workspace(text,integer,text),public.scout_reports(uuid),
  public.scout_record(uuid,jsonb),public.scout_intelligence(integer,integer[]) from public,anon,authenticated;
grant execute on function public.scout_workspace(text,integer,text),public.scout_reports(uuid) to authenticated;
grant execute on function public.scout_record(uuid,jsonb) to service_role;
grant execute on function public.scout_intelligence(integer,integer[]) to anon,authenticated;
