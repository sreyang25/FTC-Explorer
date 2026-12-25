-- Run separately in the SQL Editor. Copy the one-time result directly to Actions secrets.
-- Rotation invalidates the previous publisher token.
create temp table ftc_issued on commit drop as
select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') as publisher_token;
alter table ftc_issued enable row level security;
do $$
declare
    digest text;
begin
    digest := (select encode(sha256(convert_to(publisher_token, 'UTF8')), 'hex') from pg_temp.ftc_issued);
    execute format('create or replace function public.ftc_publisher_digest() returns text language sql immutable set search_path = '''' as %L',
                   format('select %L::text', digest));
end;
$$;
select publisher_token from pg_temp.ftc_issued;
