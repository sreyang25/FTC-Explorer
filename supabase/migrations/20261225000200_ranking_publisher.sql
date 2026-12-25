-- Only the scheduled job has the token. No service role key leaves Supabase.
begin;
create function public.ftc_publisher_digest() returns text
language sql immutable set search_path = '' as 'select null::text';
revoke all on function public.ftc_publisher_digest() from public, anon, authenticated;

create function public.ftc_publish(
    p_season integer, p_offset integer default 0,
    p_events jsonb default null, p_rankings jsonb default null
) returns setof public.rating_events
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

    if p_events is null and p_rankings is null then
        return query select * from public.rating_events where season = p_season
            order by code limit 100 offset p_offset;
    elsif p_events is not null and p_rankings is null then
        insert into public.rating_events (season, code, checked, estimates)
        select season, code, checked, estimates
        from jsonb_populate_recordset(null::public.rating_events, p_events)
        where season = p_season
        on conflict (season, code) do update set checked = excluded.checked, estimates = excluded.estimates;
        if not found then raise exception 'No valid checkpoints'; end if;
    elsif p_events is null and jsonb_array_length(p_rankings) = 4 then
        if (select count(distinct metric) from jsonb_populate_recordset(null::public.world_rankings, p_rankings)
            where season = p_season and (metric <> 'np' or jsonb_array_length(rows) > 0)) <> 4
        then raise exception 'Incomplete publication'; end if;
        insert into public.world_rankings (season, metric, published, events, rows)
        select season, metric, published, events, rows
        from jsonb_populate_recordset(null::public.world_rankings, p_rankings)
        on conflict (season, metric) do update set published = excluded.published,
            events = excluded.events, rows = excluded.rows;
    else
        raise exception 'Invalid publisher request';
    end if;
end;
$$;
revoke all on function public.ftc_publish(integer, integer, jsonb, jsonb) from public, authenticated;
grant execute on function public.ftc_publish(integer, integer, jsonb, jsonb) to anon;
commit;
