create table if not exists public.cosplayer_photos (
  name_key text primary key check (char_length(name_key) between 1 and 160),
  display_name text not null check (char_length(display_name) between 1 and 80),
  photo_path text not null unique check (photo_path ~ '^[0-9a-f-]+\.jpg$'),
  created_at timestamptz not null default now()
);

alter table public.cosplayer_photos enable row level security;
grant select, insert on public.cosplayer_photos to anon, authenticated;

drop policy if exists "Anyone can view cosplayer photos" on public.cosplayer_photos;
create policy "Anyone can view cosplayer photos"
  on public.cosplayer_photos for select
  to anon, authenticated
  using (true);

drop policy if exists "Anyone can add cosplayer photos" on public.cosplayer_photos;
create policy "Anyone can add cosplayer photos"
  on public.cosplayer_photos for insert
  to anon, authenticated
  with check (true);

create table if not exists public.cosplayer_facebook_profiles (
  name_key text primary key check (char_length(name_key) between 1 and 160),
  display_name text not null check (char_length(display_name) between 1 and 80),
  facebook_url text not null check (char_length(facebook_url) <= 2048),
  updated_at timestamptz not null default now()
);

create table if not exists public.cosplayer_name_directory (
  name_key text primary key check (char_length(name_key) between 1 and 160),
  display_name text not null check (char_length(display_name) between 1 and 80),
  created_at timestamptz not null default now()
);

alter table public.cosplayer_name_directory enable row level security;
revoke all on table public.cosplayer_name_directory from public, anon, authenticated;
grant select on table public.cosplayer_name_directory to anon, authenticated;

drop policy if exists "Anyone can view cosplayer name directory" on public.cosplayer_name_directory;
create policy "Anyone can view cosplayer name directory"
  on public.cosplayer_name_directory for select
  to anon, authenticated
  using (true);

insert into public.cosplayer_name_directory (name_key, display_name)
select name_key, display_name
from public.cosplayer_photos
on conflict (name_key) do nothing;

insert into public.cosplayer_name_directory (name_key, display_name)
select name_key, display_name
from public.cosplayer_facebook_profiles
on conflict (name_key) do nothing;

alter table public.cosplayer_facebook_profiles enable row level security;
revoke all on table public.cosplayer_facebook_profiles from public, anon, authenticated;
grant select on table public.cosplayer_facebook_profiles to anon, authenticated;

drop policy if exists "Anyone can view cosplayer Facebook profiles" on public.cosplayer_facebook_profiles;
create policy "Anyone can view cosplayer Facebook profiles"
  on public.cosplayer_facebook_profiles for select
  to anon, authenticated
  using (true);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('cosplayer-photos', 'cosplayer-photos', true, 204800, array['image/jpeg'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Anyone can view shared cosplayer photos" on storage.objects;
create policy "Anyone can view shared cosplayer photos"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'cosplayer-photos');

drop policy if exists "Anyone can add shared cosplayer photos" on storage.objects;
create policy "Anyone can add shared cosplayer photos"
  on storage.objects for insert
  to anon, authenticated
  with check (
    bucket_id = 'cosplayer-photos'
    and name ~ '^[0-9a-f-]+\.jpg$'
  );

create table if not exists public.cosplayer_photo_proposals (
  id uuid primary key default gen_random_uuid(),
  name_key text not null references public.cosplayer_photos(name_key) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 80),
  current_photo_path text not null check (current_photo_path ~ '^[0-9a-f-]+\.jpg$'),
  proposed_photo_path text not null unique check (proposed_photo_path ~ '^[0-9a-f-]+\.jpg$'),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'rejected', 'stale'))
);

create index if not exists cosplayer_photo_proposals_pending_idx
  on public.cosplayer_photo_proposals (name_key, expires_at)
  where status = 'pending';

create table if not exists public.cosplayer_photo_votes (
  proposal_id uuid not null references public.cosplayer_photo_proposals(id) on delete cascade,
  voter_id uuid not null,
  choice text not null check (choice in ('current', 'proposed')),
  created_at timestamptz not null default now(),
  primary key (proposal_id, voter_id)
);

alter table public.cosplayer_photo_proposals enable row level security;
alter table public.cosplayer_photo_votes enable row level security;

revoke all on public.cosplayer_photo_proposals from anon, authenticated;
grant select on public.cosplayer_photo_proposals to anon, authenticated;
revoke all on public.cosplayer_photo_votes from anon, authenticated;

drop policy if exists "Anyone can view photo proposals" on public.cosplayer_photo_proposals;
create policy "Anyone can view photo proposals"
  on public.cosplayer_photo_proposals for select
  to anon, authenticated
  using (true);

create or replace function public.get_cosplayer_photo_vote_summary(
  p_proposal_id uuid,
  p_voter_id uuid
)
returns table (current_votes bigint, proposed_votes bigint, has_voted boolean)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    count(*) filter (where v.choice = 'current'),
    count(*) filter (where v.choice = 'proposed'),
    coalesce(bool_or(v.voter_id = p_voter_id), false)
  from public.cosplayer_photo_votes as v
  where v.proposal_id = p_proposal_id;
$$;

create or replace function public.cast_cosplayer_photo_vote(
  p_proposal_id uuid,
  p_voter_id uuid,
  p_choice text
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_proposal public.cosplayer_photo_proposals%rowtype;
  v_inserted integer;
begin
  if p_choice not in ('current', 'proposed') then
    raise exception 'Choose one of the displayed photos.';
  end if;

  select * into v_proposal
  from public.cosplayer_photo_proposals
  where id = p_proposal_id
  for update;

  if not found or v_proposal.status <> 'pending' or v_proposal.expires_at <= clock_timestamp() then
    raise exception 'This photo vote has already ended.';
  end if;

  insert into public.cosplayer_photo_votes (proposal_id, voter_id, choice)
  values (p_proposal_id, p_voter_id, p_choice)
  on conflict (proposal_id, voter_id) do nothing;

  get diagnostics v_inserted = row_count;
  return v_inserted = 1;
end;
$$;

create or replace function public.finish_cosplayer_photo_vote(p_proposal_id uuid)
returns table (
  proposal_id uuid,
  vote_status text,
  current_photo_path text,
  current_votes bigint,
  proposed_votes bigint
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_proposal public.cosplayer_photo_proposals%rowtype;
  v_photo public.cosplayer_photos%rowtype;
  v_current_votes bigint;
  v_proposed_votes bigint;
  v_has_photo boolean;
begin
  select * into v_proposal
  from public.cosplayer_photo_proposals
  where id = p_proposal_id;

  if not found then
    return;
  end if;

  select * into v_photo
  from public.cosplayer_photos
  where name_key = v_proposal.name_key
  for update;
  v_has_photo := found;

  select * into v_proposal
  from public.cosplayer_photo_proposals
  where id = p_proposal_id
  for update;

  if not found then
    return;
  end if;

  select
    count(*) filter (where choice = 'current'),
    count(*) filter (where choice = 'proposed')
  into v_current_votes, v_proposed_votes
  from public.cosplayer_photo_votes
  where cosplayer_photo_votes.proposal_id = p_proposal_id;

  if v_proposal.status = 'pending' then
    if v_proposal.expires_at > clock_timestamp() then
      raise exception 'This photo vote is still open.';
    elsif not v_has_photo or v_photo.photo_path <> v_proposal.current_photo_path then
      update public.cosplayer_photo_proposals
      set status = 'stale'
      where id = p_proposal_id;
      v_proposal.status := 'stale';
    elsif v_proposed_votes > v_current_votes then
      update public.cosplayer_photos
      set photo_path = v_proposal.proposed_photo_path
      where name_key = v_proposal.name_key;
      update public.cosplayer_photo_proposals
      set status = 'accepted'
      where id = p_proposal_id;
      v_proposal.status := 'accepted';
      v_photo.photo_path := v_proposal.proposed_photo_path;
    else
      update public.cosplayer_photo_proposals
      set status = 'rejected'
      where id = p_proposal_id;
      v_proposal.status := 'rejected';
    end if;
  end if;

  return query
  select v_proposal.id, v_proposal.status, v_photo.photo_path, v_current_votes, v_proposed_votes;
end;
$$;

create or replace function public.start_cosplayer_photo_vote(
  p_name_key text,
  p_proposed_photo_path text
)
returns table (
  proposal_id uuid,
  name_key text,
  display_name text,
  current_photo_path text,
  proposed_photo_path text,
  expires_at timestamptz,
  status text,
  started boolean
)
language plpgsql
security definer
set search_path = public, storage, pg_temp
as $$
declare
  v_photo public.cosplayer_photos%rowtype;
  v_active public.cosplayer_photo_proposals%rowtype;
  v_expired record;
  v_new_id uuid;
  v_expires_at timestamptz;
begin
  if p_name_key is null or char_length(p_name_key) not between 1 and 160 then
    raise exception 'A valid cosplayer name is required.';
  end if;
  if p_proposed_photo_path is null or p_proposed_photo_path !~ '^[0-9a-f-]+\.jpg$' then
    raise exception 'The proposed photo path is invalid.';
  end if;

  select * into v_photo
  from public.cosplayer_photos
  where cosplayer_photos.name_key = p_name_key
  for update;

  if not found then
    raise exception 'There is no shared photo to replace.';
  end if;
  if v_photo.photo_path = p_proposed_photo_path then
    raise exception 'The proposed photo is already the shared photo.';
  end if;
  if not exists (
    select 1 from storage.objects
    where bucket_id = 'cosplayer-photos'
      and name = p_proposed_photo_path
  ) then
    raise exception 'Upload the proposed photo before starting a vote.';
  end if;

  for v_expired in
    select id
    from public.cosplayer_photo_proposals
    where cosplayer_photo_proposals.name_key = p_name_key
      and cosplayer_photo_proposals.status = 'pending'
      and cosplayer_photo_proposals.expires_at <= clock_timestamp()
  loop
    perform 1 from public.finish_cosplayer_photo_vote(v_expired.id);
  end loop;

  select * into v_active
  from public.cosplayer_photo_proposals
  where cosplayer_photo_proposals.name_key = p_name_key
    and cosplayer_photo_proposals.status = 'pending'
    and cosplayer_photo_proposals.expires_at > clock_timestamp()
  order by created_at
  limit 1;

  if found then
    return query
    select v_active.id, v_active.name_key, v_active.display_name,
      v_active.current_photo_path, v_active.proposed_photo_path,
      v_active.expires_at, v_active.status, false;
    return;
  end if;

  select * into v_photo
  from public.cosplayer_photos
  where cosplayer_photos.name_key = p_name_key
  for update;

  v_new_id := gen_random_uuid();
  v_expires_at := clock_timestamp() + interval '5 minutes';

  insert into public.cosplayer_photo_proposals (
    id, name_key, display_name, current_photo_path, proposed_photo_path, expires_at
  )
  values (
    v_new_id, v_photo.name_key, v_photo.display_name,
    v_photo.photo_path, p_proposed_photo_path, v_expires_at
  );

  return query
  select v_new_id, v_photo.name_key, v_photo.display_name,
    v_photo.photo_path, p_proposed_photo_path, v_expires_at, 'pending'::text, true;
end;
$$;

create or replace function public.set_cosplayer_facebook_url(
  p_name_key text,
  p_display_name text,
  p_facebook_url text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name_key text;
  v_display_name text;
begin
  v_name_key := lower(btrim(p_name_key));
  v_display_name := btrim(p_display_name);

  if v_name_key is null or char_length(v_name_key) not between 1 and 160 then
    raise exception 'A valid cosplayer name is required.';
  end if;
  if v_display_name is null or char_length(v_display_name) not between 1 and 80 then
    raise exception 'A valid display name is required.';
  end if;
  if p_facebook_url is null
    or char_length(p_facebook_url) > 2048
    or (p_facebook_url <> '' and p_facebook_url !~* '^https?://') then
    raise exception 'Enter a valid HTTP or HTTPS profile link.';
  end if;

  insert into public.cosplayer_facebook_profiles (name_key, display_name, facebook_url, updated_at)
  values (v_name_key, v_display_name, p_facebook_url, clock_timestamp())
  on conflict (name_key) do update
  set display_name = excluded.display_name,
      facebook_url = excluded.facebook_url,
      updated_at = clock_timestamp();
end;
$$;

create or replace function public.register_cosplayer_names(p_display_names text[])
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if p_display_names is null
    or cardinality(p_display_names) = 0
    or cardinality(p_display_names) > 500 then
    raise exception 'Register between 1 and 500 cosplayer names at a time.';
  end if;

  if exists (
    select 1
    from unnest(p_display_names) as names(display_name)
    where display_name is null
      or char_length(btrim(display_name)) not between 1 and 80
  ) then
    raise exception 'Cosplayer names must be between 1 and 80 characters.';
  end if;

  insert into public.cosplayer_name_directory (name_key, display_name)
  select distinct on (lower(btrim(display_name)))
    lower(btrim(display_name)),
    btrim(display_name)
  from unnest(p_display_names) as names(display_name)
  order by lower(btrim(display_name)), btrim(display_name)
  on conflict (name_key) do update
  set display_name = excluded.display_name;
end;
$$;

revoke all on function public.get_cosplayer_photo_vote_summary(uuid, uuid) from public;
revoke all on function public.cast_cosplayer_photo_vote(uuid, uuid, text) from public;
revoke all on function public.finish_cosplayer_photo_vote(uuid) from public;
revoke all on function public.start_cosplayer_photo_vote(text, text) from public;
revoke all on function public.set_cosplayer_facebook_url(text, text, text) from public;
revoke all on function public.register_cosplayer_names(text[]) from public;

grant execute on function public.get_cosplayer_photo_vote_summary(uuid, uuid) to anon, authenticated;
grant execute on function public.cast_cosplayer_photo_vote(uuid, uuid, text) to anon, authenticated;
grant execute on function public.finish_cosplayer_photo_vote(uuid) to anon, authenticated;
grant execute on function public.start_cosplayer_photo_vote(text, text) to anon, authenticated;
grant execute on function public.set_cosplayer_facebook_url(text, text, text) to anon, authenticated;
grant execute on function public.register_cosplayer_names(text[]) to anon, authenticated;
