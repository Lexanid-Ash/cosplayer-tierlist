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

drop function if exists public.register_cosplayer_names(text[]);
create function public.register_cosplayer_names(p_display_names text[])
returns table (name_key text, display_name text, owner_id uuid)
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
    where names.display_name is null
      or char_length(btrim(names.display_name)) not between 1 and 80
  ) then
    raise exception 'Cosplayer names must be between 1 and 80 characters.';
  end if;

  insert into public.cosplayer_name_directory (name_key, display_name)
  select distinct on (lower(btrim(names.display_name)))
    lower(btrim(names.display_name)),
    btrim(names.display_name)
  from unnest(p_display_names) as names(display_name)
  order by lower(btrim(names.display_name)), btrim(names.display_name)
  on conflict (name_key) do nothing;

  return query
  select d.name_key, d.display_name, d.owner_id
  from public.cosplayer_name_directory d
  where d.name_key in (
    select distinct lower(btrim(names.display_name))
    from unnest(p_display_names) as names(display_name)
  );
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

create table if not exists public.cosplayer_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username = lower(username) and username ~ '^[a-z0-9_]{3,24}$'),
  display_name text not null check (char_length(btrim(display_name)) between 1 and 60),
  bio text not null default '' check (char_length(bio) <= 500),
  avatar_path text check (avatar_path is null or avatar_path ~ '^[0-9a-f-]+\.jpg$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.cosplayer_mutuals (
  user_a uuid not null references auth.users(id) on delete cascade,
  user_b uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_a, user_b),
  check (user_a < user_b)
);

alter table public.cosplayer_name_directory
  add column if not exists owner_id uuid;
alter table public.cosplayer_name_directory
  drop constraint if exists cosplayer_name_directory_owner_id_fkey;
alter table public.cosplayer_name_directory
  add constraint cosplayer_name_directory_owner_id_fkey
  foreign key (owner_id) references auth.users(id) on delete set null;
alter table public.cosplayer_name_directory
  add column if not exists photo_changes_locked boolean not null default false;

alter table public.cosplayer_photos
  drop constraint if exists cosplayer_photos_name_key_fkey;
alter table public.cosplayer_photos
  add constraint cosplayer_photos_name_key_fkey
  foreign key (name_key) references public.cosplayer_name_directory(name_key)
  on update cascade on delete cascade;

alter table public.cosplayer_facebook_profiles
  drop constraint if exists cosplayer_facebook_profiles_name_key_fkey;
alter table public.cosplayer_facebook_profiles
  add constraint cosplayer_facebook_profiles_name_key_fkey
  foreign key (name_key) references public.cosplayer_name_directory(name_key)
  on update cascade on delete cascade;

alter table public.cosplayer_photo_proposals
  add column if not exists proposed_by uuid;
alter table public.cosplayer_photo_proposals
  drop constraint if exists cosplayer_photo_proposals_proposed_by_fkey;
alter table public.cosplayer_photo_proposals
  add constraint cosplayer_photo_proposals_proposed_by_fkey
  foreign key (proposed_by) references auth.users(id) on delete set null;
alter table public.cosplayer_photo_proposals
  drop constraint if exists cosplayer_photo_proposals_name_key_fkey;
alter table public.cosplayer_photo_proposals
  add constraint cosplayer_photo_proposals_name_key_fkey
  foreign key (name_key) references public.cosplayer_photos(name_key)
  on update cascade on delete cascade;

create table if not exists public.cosplayer_moderators (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.cosplayer_claim_requests (
  id uuid primary key default gen_random_uuid(),
  name_key text not null references public.cosplayer_name_directory(name_key)
    on update cascade on delete cascade,
  requester_id uuid not null references auth.users(id) on delete cascade,
  owner_id_at_request uuid references auth.users(id) on delete set null,
  status text not null default 'pending'
    check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

create unique index if not exists cosplayer_claim_requests_one_pending_per_name
  on public.cosplayer_claim_requests (name_key)
  where status = 'pending';

create table if not exists public.cosplayer_notifications (
  id uuid primary key default gen_random_uuid(),
  recipient_id uuid not null references auth.users(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  notification_type text not null check (notification_type in (
    'photo_vote_started', 'photo_vote_result', 'claim_request',
    'claim_decision', 'new_message', 'new_mutual'
  )),
  name_key text,
  proposal_id uuid references public.cosplayer_photo_proposals(id) on delete set null,
  claim_request_id uuid references public.cosplayer_claim_requests(id) on delete set null,
  message text not null check (char_length(message) between 1 and 500),
  created_at timestamptz not null default now(),
  read_at timestamptz
);

alter table public.cosplayer_notifications
  drop constraint if exists cosplayer_notifications_notification_type_check;
alter table public.cosplayer_notifications
  add constraint cosplayer_notifications_notification_type_check
  check (notification_type in (
    'photo_vote_started', 'photo_vote_result', 'claim_request',
    'claim_decision', 'new_message', 'new_mutual'
  ));

create index if not exists cosplayer_notifications_unread_idx
  on public.cosplayer_notifications (recipient_id, created_at desc)
  where read_at is null;

create table if not exists public.cosplayer_direct_messages (
  id bigint generated always as identity primary key,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  check (sender_id <> recipient_id)
);

create index if not exists cosplayer_direct_messages_conversation_idx
  on public.cosplayer_direct_messages (sender_id, recipient_id, created_at);

create table if not exists public.cosplayer_asset_cleanup (
  user_id uuid not null references auth.users(id) on delete cascade,
  bucket_id text not null check (bucket_id = 'cosplayer-photos'),
  object_path text not null check (object_path ~ '^[0-9a-f-]+\.jpg$'),
  created_at timestamptz not null default now(),
  primary key (user_id, bucket_id, object_path)
);

alter table public.cosplayer_profiles enable row level security;
alter table public.cosplayer_mutuals enable row level security;
alter table public.cosplayer_moderators enable row level security;
alter table public.cosplayer_claim_requests enable row level security;
alter table public.cosplayer_notifications enable row level security;
alter table public.cosplayer_direct_messages enable row level security;
alter table public.cosplayer_asset_cleanup enable row level security;

revoke all on public.cosplayer_profiles from public, anon, authenticated;
grant select on public.cosplayer_profiles to anon, authenticated;

revoke all on public.cosplayer_mutuals from public, anon, authenticated;
grant select on public.cosplayer_mutuals to authenticated;

revoke all on public.cosplayer_moderators from public, anon, authenticated;
grant select (user_id) on public.cosplayer_moderators to authenticated;
revoke all on public.cosplayer_claim_requests from public, anon, authenticated;
grant select on public.cosplayer_claim_requests to authenticated;

revoke all on public.cosplayer_notifications from public, anon, authenticated;
grant select on public.cosplayer_notifications to authenticated;

revoke all on public.cosplayer_direct_messages from public, anon, authenticated;
grant select on public.cosplayer_direct_messages to authenticated;
grant update (read_at) on public.cosplayer_direct_messages to authenticated;

revoke all on public.cosplayer_asset_cleanup from public, anon, authenticated;

drop policy if exists "Anyone can add cosplayer photos" on public.cosplayer_photos;
revoke insert, update, delete on public.cosplayer_photos from public, anon, authenticated;
grant select on public.cosplayer_photos to anon, authenticated;

create or replace function public.can_delete_cosplayer_photo_asset(p_object_path text)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.cosplayer_asset_cleanup c
    where c.user_id = auth.uid()
      and c.bucket_id = 'cosplayer-photos'
      and c.object_path = p_object_path
  );
$$;

drop policy if exists "Anyone can add shared cosplayer photos" on storage.objects;
drop policy if exists "Owners can remove queued cosplayer photos" on storage.objects;
drop policy if exists "Authenticated users can upload shared cosplayer photos" on storage.objects;
create policy "Authenticated users can upload shared cosplayer photos"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'cosplayer-photos'
    and name ~ '^[0-9a-f-]+\.jpg$'
  );
create policy "Owners can remove queued cosplayer photos"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'cosplayer-photos'
    and public.can_delete_cosplayer_photo_asset(name)
  );

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('cosplayer-avatars', 'cosplayer-avatars', true, 204800, array['image/jpeg'])
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Anyone can view cosplayer account avatars" on storage.objects;
drop policy if exists "Users can upload their own cosplayer avatar" on storage.objects;
drop policy if exists "Users can update their own cosplayer avatar" on storage.objects;
create policy "Anyone can view cosplayer account avatars"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'cosplayer-avatars');
create policy "Users can upload their own cosplayer avatar"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'cosplayer-avatars'
    and name = auth.uid()::text || '.jpg'
  );
create policy "Users can update their own cosplayer avatar"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'cosplayer-avatars'
    and name = auth.uid()::text || '.jpg'
  )
  with check (
    bucket_id = 'cosplayer-avatars'
    and name = auth.uid()::text || '.jpg'
  );

drop policy if exists "Anyone can view profiles" on public.cosplayer_profiles;
create policy "Anyone can view profiles"
  on public.cosplayer_profiles for select to anon, authenticated
  using (true);

drop policy if exists "Members can view their mutual connections" on public.cosplayer_mutuals;
create policy "Members can view their mutual connections"
  on public.cosplayer_mutuals for select to authenticated
  using (user_a = auth.uid() or user_b = auth.uid());

drop policy if exists "Users can view their moderator status" on public.cosplayer_moderators;
create policy "Users can view their moderator status"
  on public.cosplayer_moderators for select to authenticated
  using (user_id = auth.uid());

drop policy if exists "Users can view their own claim requests" on public.cosplayer_claim_requests;
create policy "Users can view their own claim requests"
  on public.cosplayer_claim_requests for select to authenticated
  using (
    requester_id = auth.uid()
    or owner_id_at_request = auth.uid()
    or (
      owner_id_at_request is null
      and exists (select 1 from public.cosplayer_moderators m where m.user_id = auth.uid())
    )
  );

drop policy if exists "Users can read their notifications" on public.cosplayer_notifications;
create policy "Users can read their notifications"
  on public.cosplayer_notifications for select to authenticated
  using (recipient_id = auth.uid());
drop policy if exists "Users can mark their notifications read" on public.cosplayer_notifications;
create policy "Users can mark their notifications read"
  on public.cosplayer_notifications for update to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

drop policy if exists "Message participants can read messages" on public.cosplayer_direct_messages;
create policy "Message participants can read messages"
  on public.cosplayer_direct_messages for select to authenticated
  using (sender_id = auth.uid() or recipient_id = auth.uid());
drop policy if exists "Recipients can mark messages read" on public.cosplayer_direct_messages;
create policy "Recipients can mark messages read"
  on public.cosplayer_direct_messages for update to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

create or replace function public.save_my_profile(
  p_username text,
  p_display_name text,
  p_bio text,
  p_avatar_path text
)
returns void
language plpgsql
security definer
set search_path = public, storage, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_username text := lower(btrim(p_username));
  v_display_name text := btrim(p_display_name);
  v_bio text := btrim(coalesce(p_bio, ''));
  v_avatar_path text := nullif(btrim(coalesce(p_avatar_path, '')), '');
begin
  if v_user_id is null then
    raise exception 'Sign in to save your profile.';
  end if;
  if v_username !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'Usernames must be 3–24 characters and use lowercase letters, numbers, or underscores.';
  end if;
  if char_length(v_display_name) not between 1 and 60 then
    raise exception 'Display names must be between 1 and 60 characters.';
  end if;
  if char_length(v_bio) > 500 then
    raise exception 'Profile bios must be 500 characters or fewer.';
  end if;
  if v_avatar_path is not null then
    if v_avatar_path <> (v_user_id::text || '.jpg')
      or not exists (
        select 1 from storage.objects
        where bucket_id = 'cosplayer-avatars' and name = v_avatar_path
      ) then
      raise exception 'Upload your profile picture before saving.';
    end if;
  end if;

  insert into public.cosplayer_profiles (user_id, username, display_name, bio, avatar_path, updated_at)
  values (v_user_id, v_username, v_display_name, v_bio, v_avatar_path, clock_timestamp())
  on conflict (user_id) do update
  set username = excluded.username,
      display_name = excluded.display_name,
      bio = excluded.bio,
      avatar_path = excluded.avatar_path,
      updated_at = clock_timestamp();
end;
$$;

create or replace function public.connect_cosplayer_mutual(p_target_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_display_name text;
  v_rows integer;
begin
  if v_user_id is null then
    raise exception 'Sign in to connect as mutuals.';
  end if;
  if p_target_user_id is null or p_target_user_id = v_user_id then
    raise exception 'That QR code cannot connect you to this account.';
  end if;

  select p.display_name into v_display_name
  from public.cosplayer_profiles p
  where p.user_id = v_user_id;
  if not found then
    raise exception 'Finish setting up your profile before connecting as mutuals.';
  end if;
  if not exists (
    select 1 from public.cosplayer_profiles p
    where p.user_id = p_target_user_id
  ) then
    raise exception 'The QR code owner profile could not be found.';
  end if;

  if v_user_id < p_target_user_id then
    insert into public.cosplayer_mutuals (user_a, user_b)
    values (v_user_id, p_target_user_id)
    on conflict do nothing;
  else
    insert into public.cosplayer_mutuals (user_a, user_b)
    values (p_target_user_id, v_user_id)
    on conflict do nothing;
  end if;
  get diagnostics v_rows = row_count;

  if v_rows > 0 then
    insert into public.cosplayer_notifications (
      recipient_id, actor_id, notification_type, message
    )
    values (
      p_target_user_id,
      v_user_id,
      'new_mutual',
      'You are now mutuals with ' || v_display_name || '.'
    );
  end if;
  return v_rows > 0;
end;
$$;

create or replace function public.get_cosplayer_mutuals()
returns table (
  user_id uuid,
  username text,
  display_name text,
  bio text,
  avatar_path text,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select p.user_id, p.username, p.display_name, p.bio, p.avatar_path, m.created_at
  from public.cosplayer_mutuals m
  join public.cosplayer_profiles p
    on p.user_id = case when m.user_a = auth.uid() then m.user_b else m.user_a end
  where auth.uid() is not null
    and (m.user_a = auth.uid() or m.user_b = auth.uid())
  order by m.created_at desc;
$$;

create or replace function public.register_cosplayer_names(p_display_names text[])
returns table (name_key text, display_name text, owner_id uuid)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
begin
  if v_user_id is null then
    raise exception 'Sign in to add a cosplayer to the community directory.';
  end if;
  if p_display_names is null
    or cardinality(p_display_names) = 0
    or cardinality(p_display_names) > 500 then
    raise exception 'Register between 1 and 500 cosplayer names at a time.';
  end if;

  if exists (
    select 1
    from unnest(p_display_names) as names(display_name)
    where names.display_name is null
      or char_length(btrim(names.display_name)) not between 1 and 80
  ) then
    raise exception 'Cosplayer names must be between 1 and 80 characters.';
  end if;

  insert into public.cosplayer_name_directory (name_key, display_name, owner_id)
  select distinct on (lower(btrim(names.display_name)))
    lower(btrim(names.display_name)),
    btrim(names.display_name),
    v_user_id
  from unnest(p_display_names) as names(display_name)
  order by lower(btrim(names.display_name)), btrim(names.display_name)
  on conflict on constraint cosplayer_name_directory_pkey do nothing;

  return query
  select d.name_key, d.display_name, d.owner_id
  from public.cosplayer_name_directory d
  where d.name_key in (
    select distinct lower(btrim(names.display_name))
    from unnest(p_display_names) as names(display_name)
  );
end;
$$;

create or replace function public.create_cosplayer_profile(
  p_display_name text,
  p_facebook_url text default ''
)
returns table (name_key text, display_name text, owner_id uuid)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name_key text := lower(btrim(p_display_name));
  v_display_name text := btrim(p_display_name);
  v_facebook_url text := btrim(coalesce(p_facebook_url, ''));
  v_owner_id uuid := auth.uid();
begin
  if v_name_key is null or char_length(v_display_name) not between 1 and 80 then
    raise exception 'Cosplayer names must be between 1 and 80 characters.';
  end if;
  if char_length(v_facebook_url) > 2048
    or (v_facebook_url <> '' and v_facebook_url !~* '^https?://') then
    raise exception 'Enter a valid HTTP or HTTPS profile link.';
  end if;

  insert into public.cosplayer_name_directory (name_key, display_name, owner_id)
  values (v_name_key, v_display_name, v_owner_id)
  on conflict on constraint cosplayer_name_directory_pkey do nothing;
  if not found then
    raise exception 'A community cosplayer with that name already exists.';
  end if;

  if v_facebook_url <> '' then
    insert into public.cosplayer_facebook_profiles (name_key, display_name, facebook_url, updated_at)
    values (v_name_key, v_display_name, v_facebook_url, clock_timestamp());
  end if;

  return query select v_name_key, v_display_name, v_owner_id;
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
  v_user_id uuid := auth.uid();
  v_name_key text := lower(btrim(p_name_key));
  v_display_name text := btrim(p_display_name);
begin
  if v_user_id is null then
    raise exception 'Sign in to edit shared cosplayer details.';
  end if;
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
  if not exists (
    select 1 from public.cosplayer_name_directory
    where name_key = v_name_key and owner_id = v_user_id
  ) then
    raise exception 'Only the cosplayer owner can edit this shared Facebook link.';
  end if;

  insert into public.cosplayer_facebook_profiles (name_key, display_name, facebook_url, updated_at)
  values (v_name_key, v_display_name, p_facebook_url, clock_timestamp())
  on conflict (name_key) do update
  set display_name = excluded.display_name,
      facebook_url = excluded.facebook_url,
      updated_at = clock_timestamp();
end;
$$;

create or replace function public.rename_owned_cosplayer(
  p_old_name_key text,
  p_new_display_name text
)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_old_key text := lower(btrim(p_old_name_key));
  v_new_name text := btrim(p_new_display_name);
  v_new_key text;
begin
  if v_user_id is null then
    raise exception 'Sign in to rename a community cosplayer.';
  end if;
  if char_length(v_new_name) not between 1 and 80 then
    raise exception 'Cosplayer names must be between 1 and 80 characters.';
  end if;
  v_new_key := lower(v_new_name);
  if not exists (
    select 1 from public.cosplayer_name_directory
    where name_key = v_old_key and owner_id = v_user_id
  ) then
    raise exception 'Only the owner can rename this community cosplayer.';
  end if;
  if v_old_key <> v_new_key and exists (
    select 1 from public.cosplayer_name_directory where name_key = v_new_key
  ) then
    raise exception 'A community cosplayer already uses that name.';
  end if;

  update public.cosplayer_name_directory
  set name_key = v_new_key, display_name = v_new_name
  where name_key = v_old_key;
  update public.cosplayer_photos
  set display_name = v_new_name
  where name_key = v_new_key;
  update public.cosplayer_facebook_profiles
  set display_name = v_new_name, updated_at = clock_timestamp()
  where name_key = v_new_key;
  update public.cosplayer_photo_proposals
  set display_name = v_new_name
  where name_key = v_new_key;
  return v_new_key;
end;
$$;

create or replace function public.set_cosplayer_photo(
  p_name_key text,
  p_display_name text,
  p_photo_path text
)
returns text
language plpgsql
security definer
set search_path = public, storage, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_old_path text;
begin
  if v_user_id is null then
    raise exception 'Sign in to change a shared cosplayer photo.';
  end if;
  if not exists (
    select 1 from public.cosplayer_name_directory
    where name_key = p_name_key and owner_id = v_user_id
  ) then
    raise exception 'Only the cosplayer owner can change this photo without a vote.';
  end if;
  if p_photo_path is null or p_photo_path !~ '^[0-9a-f-]+\.jpg$'
    or not exists (
      select 1 from storage.objects
      where bucket_id = 'cosplayer-photos' and name = p_photo_path
    ) then
    raise exception 'Upload a valid JPEG before changing the shared photo.';
  end if;

  select photo_path into v_old_path
  from public.cosplayer_photos
  where name_key = p_name_key
  for update;

  if v_old_path is not null and v_old_path <> p_photo_path then
    insert into public.cosplayer_asset_cleanup (user_id, bucket_id, object_path)
    values (v_user_id, 'cosplayer-photos', v_old_path)
    on conflict do nothing;
  end if;

  insert into public.cosplayer_photos (name_key, display_name, photo_path)
  values (p_name_key, p_display_name, p_photo_path)
  on conflict (name_key) do update
  set display_name = excluded.display_name,
      photo_path = excluded.photo_path;

  return v_old_path;
end;
$$;

create or replace function public.set_cosplayer_photo_lock(
  p_name_key text,
  p_locked boolean
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_locked boolean;
begin
  if auth.uid() is null then
    raise exception 'Sign in to change community photo lock settings.';
  end if;
  if p_locked is null then
    raise exception 'Choose whether community photo changes should be locked.';
  end if;

  update public.cosplayer_name_directory
  set photo_changes_locked = p_locked
  where name_key = p_name_key
    and owner_id = auth.uid()
  returning photo_changes_locked into v_locked;
  if not found then
    raise exception 'Only the cosplayer owner can change this photo lock.';
  end if;
  return v_locked;
end;
$$;

create or replace function public.get_my_photo_cleanup_paths()
returns table (object_path text)
language sql
security definer
set search_path = public, pg_temp
as $$
  select c.object_path
  from public.cosplayer_asset_cleanup c
  where c.user_id = auth.uid()
  order by c.created_at;
$$;

create or replace function public.complete_my_photo_cleanup()
returns void
language sql
security definer
set search_path = public, storage, pg_temp
as $$
  delete from public.cosplayer_asset_cleanup c
  where c.user_id = auth.uid()
    and not exists (
      select 1 from storage.objects o
      where o.bucket_id = c.bucket_id and o.name = c.object_path
    );
$$;

create or replace function public.get_owned_cosplayer_photo_paths(p_name_key text)
returns table (object_path text)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not exists (
    select 1 from public.cosplayer_name_directory
    where name_key = p_name_key and owner_id = auth.uid()
  ) then
    raise exception 'Only the owner can remove this community cosplayer.';
  end if;

  return query
  select p.photo_path
  from public.cosplayer_photos p
  where p.name_key = p_name_key
  union
  select proposal.current_photo_path
  from public.cosplayer_photo_proposals proposal
  where proposal.name_key = p_name_key
  union
  select proposal.proposed_photo_path
  from public.cosplayer_photo_proposals proposal
  where proposal.name_key = p_name_key;
end;
$$;

create or replace function public.delete_owned_cosplayer(p_name_key text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not exists (
    select 1 from public.cosplayer_name_directory
    where name_key = p_name_key and owner_id = auth.uid()
  ) then
    raise exception 'Only the owner can remove this community cosplayer.';
  end if;

  insert into public.cosplayer_asset_cleanup (user_id, bucket_id, object_path)
  select auth.uid(), 'cosplayer-photos', paths.object_path
  from (
    select p.photo_path as object_path
    from public.cosplayer_photos p
    where p.name_key = p_name_key
    union
    select proposal.current_photo_path
    from public.cosplayer_photo_proposals proposal
    where proposal.name_key = p_name_key
    union
    select proposal.proposed_photo_path
    from public.cosplayer_photo_proposals proposal
    where proposal.name_key = p_name_key
  ) paths
  on conflict do nothing;

  delete from public.cosplayer_notifications
  where name_key = p_name_key;

  delete from public.cosplayer_name_directory
  where name_key = p_name_key and owner_id = auth.uid();
end;
$$;

create or replace function public.request_cosplayer_claim(p_name_key text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_owner_id uuid;
  v_display_name text;
  v_request_id uuid;
  v_existing public.cosplayer_claim_requests%rowtype;
begin
  if v_user_id is null then
    raise exception 'Sign in to request ownership.';
  end if;

  select owner_id, display_name into v_owner_id, v_display_name
  from public.cosplayer_name_directory
  where name_key = p_name_key;
  if not found then
    raise exception 'That community cosplayer could not be found.';
  end if;
  if v_owner_id = v_user_id then
    raise exception 'You already own this community cosplayer.';
  end if;

  select * into v_existing
  from public.cosplayer_claim_requests
  where name_key = p_name_key and status = 'pending';
  if found then
    if v_existing.requester_id = v_user_id then
      return v_existing.id;
    end if;
    raise exception 'There is already a pending ownership request for this cosplayer.';
  end if;

  if v_owner_id is null and not exists (select 1 from public.cosplayer_moderators) then
    raise exception 'No moderator is set up to review claims yet.';
  end if;

  insert into public.cosplayer_claim_requests (name_key, requester_id, owner_id_at_request)
  values (p_name_key, v_user_id, v_owner_id)
  returning id into v_request_id;

  if v_owner_id is null then
    insert into public.cosplayer_notifications (
      recipient_id, actor_id, notification_type, name_key, claim_request_id, message
    )
    select m.user_id, v_user_id, 'claim_request', p_name_key, v_request_id,
      'A user requested ownership of ' || v_display_name || '.'
    from public.cosplayer_moderators m;
  else
    insert into public.cosplayer_notifications (
      recipient_id, actor_id, notification_type, name_key, claim_request_id, message
    )
    values (
      v_owner_id, v_user_id, 'claim_request', p_name_key, v_request_id,
      'A user requested ownership of ' || v_display_name || '.'
    );
  end if;
  return v_request_id;
end;
$$;

create or replace function public.resolve_cosplayer_claim(p_request_id uuid, p_approve boolean)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request public.cosplayer_claim_requests%rowtype;
  v_current_owner uuid;
  v_display_name text;
  v_is_moderator boolean;
begin
  if auth.uid() is null then
    raise exception 'Sign in to review ownership requests.';
  end if;

  select * into v_request
  from public.cosplayer_claim_requests
  where id = p_request_id
  for update;
  if not found or v_request.status <> 'pending' then
    raise exception 'That ownership request is no longer pending.';
  end if;

  select owner_id, display_name into v_current_owner, v_display_name
  from public.cosplayer_name_directory
  where name_key = v_request.name_key
  for update;
  if not found or v_current_owner is distinct from v_request.owner_id_at_request then
    raise exception 'Ownership changed while this request was waiting. Refresh and review it again.';
  end if;

  select exists (
    select 1 from public.cosplayer_moderators where user_id = auth.uid()
  ) into v_is_moderator;
  if v_request.owner_id_at_request is null then
    if not v_is_moderator then
      raise exception 'Only a moderator can review a claim for an unowned legacy entry.';
    end if;
  elsif v_request.owner_id_at_request <> auth.uid() then
    raise exception 'Only the current owner can approve or decline this transfer request.';
  end if;

  update public.cosplayer_claim_requests
  set status = case when p_approve then 'approved' else 'rejected' end,
      resolved_at = clock_timestamp()
  where id = p_request_id;

  if p_approve then
    update public.cosplayer_name_directory
    set owner_id = v_request.requester_id,
        photo_changes_locked = false
    where name_key = v_request.name_key;
  end if;

  insert into public.cosplayer_notifications (
    recipient_id, notification_type, name_key, claim_request_id, message
  )
  values (
    v_request.requester_id, 'claim_decision', v_request.name_key, p_request_id,
    case when p_approve
      then 'Your ownership request for ' || v_display_name || ' was approved.'
      else 'Your ownership request for ' || v_display_name || ' was declined.'
    end
  );
end;
$$;

create or replace function public.release_cosplayer_ownership(p_name_key text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.cosplayer_name_directory
  set owner_id = null,
      photo_changes_locked = false
  where name_key = p_name_key and owner_id = auth.uid();
  if not found then
    raise exception 'Only the current owner can release this cosplayer.';
  end if;

  update public.cosplayer_claim_requests
  set status = 'cancelled', resolved_at = clock_timestamp()
  where name_key = p_name_key and status = 'pending';
end;
$$;

create or replace function public.send_cosplayer_message(p_recipient_id uuid, p_body text)
returns bigint
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_sender_id uuid := auth.uid();
  v_body text := btrim(p_body);
  v_message_id bigint;
begin
  if v_sender_id is null then
    raise exception 'Sign in to send a message.';
  end if;
  if p_recipient_id is null or p_recipient_id = v_sender_id then
    raise exception 'Choose another account to message.';
  end if;
  if char_length(v_body) not between 1 and 2000 then
    raise exception 'Messages must be between 1 and 2000 characters.';
  end if;
  if not exists (select 1 from public.cosplayer_profiles where user_id = p_recipient_id) then
    raise exception 'That profile is not available for messaging.';
  end if;

  insert into public.cosplayer_direct_messages (sender_id, recipient_id, body)
  values (v_sender_id, p_recipient_id, v_body)
  returning id into v_message_id;

  insert into public.cosplayer_notifications (
    recipient_id, actor_id, notification_type, message
  )
  values (p_recipient_id, v_sender_id, 'new_message', 'You received a new message.');
  return v_message_id;
end;
$$;

create or replace function public.mark_cosplayer_notifications_read(p_notification_ids uuid[])
returns void
language sql
security definer
set search_path = public, pg_temp
as $$
  update public.cosplayer_notifications
  set read_at = clock_timestamp()
  where recipient_id = auth.uid()
    and id = any(coalesce(p_notification_ids, array[]::uuid[]))
    and read_at is null;
$$;

drop function if exists public.get_cosplayer_photo_vote_summary(uuid, uuid);
create or replace function public.get_cosplayer_photo_vote_summary(p_proposal_id uuid)
returns table (current_votes bigint, proposed_votes bigint, has_voted boolean)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    count(*) filter (where v.choice = 'current'),
    count(*) filter (where v.choice = 'proposed'),
    coalesce(bool_or(v.voter_id = auth.uid()), false)
  from public.cosplayer_photo_votes as v
  where v.proposal_id = p_proposal_id;
$$;

drop function if exists public.cast_cosplayer_photo_vote(uuid, uuid, text);
create or replace function public.cast_cosplayer_photo_vote(p_proposal_id uuid, p_choice text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_proposal public.cosplayer_photo_proposals%rowtype;
  v_inserted integer;
begin
  if auth.uid() is null then
    raise exception 'Sign in to vote on a shared photo.';
  end if;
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
  if exists (
    select 1
    from public.cosplayer_name_directory d
    where d.name_key = v_proposal.name_key
      and d.photo_changes_locked
  ) then
    raise exception 'The owner locked community photo changes for this cosplayer.';
  end if;

  insert into public.cosplayer_photo_votes (proposal_id, voter_id, choice)
  values (p_proposal_id, auth.uid(), p_choice)
  on conflict (proposal_id, voter_id) do nothing;
  get diagnostics v_inserted = row_count;
  return v_inserted = 1;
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
  v_owner_id uuid;
  v_display_name text;
  v_photo_locked boolean;
  v_expired record;
  v_new_id uuid;
  v_expires_at timestamptz;
begin
  if auth.uid() is null then
    raise exception 'Sign in to propose a shared photo change.';
  end if;
  if p_name_key is null or char_length(p_name_key) not between 1 and 160 then
    raise exception 'A valid cosplayer name is required.';
  end if;
  if p_proposed_photo_path is null or p_proposed_photo_path !~ '^[0-9a-f-]+\.jpg$' then
    raise exception 'The proposed photo path is invalid.';
  end if;

  select d.owner_id, d.display_name, d.photo_changes_locked
  into v_owner_id, v_display_name, v_photo_locked
  from public.cosplayer_name_directory d
  where d.name_key = p_name_key
  for update;
  if not found then
    raise exception 'That community cosplayer could not be found.';
  end if;
  if v_owner_id = auth.uid() then
    raise exception 'Owners can replace their own photo directly.';
  end if;
  if v_photo_locked then
    raise exception 'The owner locked community photo changes for this cosplayer.';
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
    where bucket_id = 'cosplayer-photos' and name = p_proposed_photo_path
  ) then
    raise exception 'Upload the proposed photo before starting a vote.';
  end if;

  for v_expired in
    select id from public.cosplayer_photo_proposals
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
    return query select v_active.id, v_active.name_key, v_active.display_name,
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
    id, name_key, display_name, current_photo_path, proposed_photo_path, expires_at, proposed_by
  )
  values (
    v_new_id, v_photo.name_key, v_display_name,
    v_photo.photo_path, p_proposed_photo_path, v_expires_at, auth.uid()
  );

  if v_owner_id is not null then
    insert into public.cosplayer_notifications (
      recipient_id, actor_id, notification_type, name_key, proposal_id, message
    )
    values (
      v_owner_id, auth.uid(), 'photo_vote_started', p_name_key, v_new_id,
      'A new photo vote has started for ' || v_display_name || '.'
    );
  end if;

  return query select v_new_id, v_photo.name_key, v_display_name,
    v_photo.photo_path, p_proposed_photo_path, v_expires_at, 'pending'::text, true;
end;
$$;

create or replace function public.resolve_cosplayer_photo_vote(
  p_proposal_id uuid,
  p_moderator_skip boolean
)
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
  v_was_pending boolean;
  v_owner_id uuid;
  v_photo_locked boolean;
  v_result_message text;
begin
  if p_moderator_skip and not exists (
    select 1
    from public.cosplayer_moderators m
    where m.user_id = auth.uid()
  ) then
    raise exception 'Only moderators can skip an active photo vote.';
  end if;

  select * into v_proposal
  from public.cosplayer_photo_proposals
  where id = p_proposal_id;
  if not found then return; end if;

  select d.owner_id, d.photo_changes_locked
  into v_owner_id, v_photo_locked
  from public.cosplayer_name_directory d
  where d.name_key = v_proposal.name_key
  for update;
  v_was_pending := v_proposal.status = 'pending';

  select * into v_photo
  from public.cosplayer_photos
  where name_key = v_proposal.name_key
  for update;
  v_has_photo := found;

  select * into v_proposal
  from public.cosplayer_photo_proposals
  where id = p_proposal_id
  for update;
  if not found then return; end if;

  select
    count(*) filter (where choice = 'current'),
    count(*) filter (where choice = 'proposed')
  into v_current_votes, v_proposed_votes
  from public.cosplayer_photo_votes
  where cosplayer_photo_votes.proposal_id = p_proposal_id;

  if v_proposal.status = 'pending' then
    if v_proposal.expires_at > clock_timestamp() and not p_moderator_skip then
      raise exception 'This photo vote is still open.';
    elsif not v_has_photo or v_photo.photo_path <> v_proposal.current_photo_path then
      update public.cosplayer_photo_proposals set status = 'stale' where id = p_proposal_id;
      v_proposal.status := 'stale';
    elsif coalesce(v_photo_locked, false) and not p_moderator_skip then
      update public.cosplayer_photo_proposals set status = 'rejected' where id = p_proposal_id;
      v_proposal.status := 'rejected';
    elsif v_proposed_votes > v_current_votes then
      update public.cosplayer_photos
      set photo_path = v_proposal.proposed_photo_path
      where name_key = v_proposal.name_key;
      update public.cosplayer_photo_proposals set status = 'accepted' where id = p_proposal_id;
      v_proposal.status := 'accepted';
      v_photo.photo_path := v_proposal.proposed_photo_path;
    else
      update public.cosplayer_photo_proposals set status = 'rejected' where id = p_proposal_id;
      v_proposal.status := 'rejected';
    end if;
  end if;

  if v_was_pending and v_proposal.status <> 'pending' then
    v_result_message := 'The photo vote for ' || v_proposal.display_name || ' ended: ' || v_proposal.status || '.';
    if v_owner_id is not null then
      insert into public.cosplayer_notifications (
        recipient_id, notification_type, name_key, proposal_id, message
      )
      values (v_owner_id, 'photo_vote_result', v_proposal.name_key, p_proposal_id, v_result_message);
    end if;
    if v_proposal.proposed_by is not null and v_proposal.proposed_by is distinct from v_owner_id then
      insert into public.cosplayer_notifications (
        recipient_id, notification_type, name_key, proposal_id, message
      )
      values (v_proposal.proposed_by, 'photo_vote_result', v_proposal.name_key, p_proposal_id, v_result_message);
    end if;
  end if;

  return query
  select v_proposal.id, v_proposal.status, v_photo.photo_path, v_current_votes, v_proposed_votes;
end;
$$;

revoke all on function public.resolve_cosplayer_photo_vote(uuid, boolean) from public, anon, authenticated;

create or replace function public.finish_cosplayer_photo_vote(p_proposal_id uuid)
returns table (
  proposal_id uuid,
  vote_status text,
  current_photo_path text,
  current_votes bigint,
  proposed_votes bigint
)
language sql
security definer
set search_path = public, pg_temp
as $$
  select * from public.resolve_cosplayer_photo_vote(p_proposal_id, false);
$$;

create or replace function public.skip_cosplayer_photo_vote(p_proposal_id uuid)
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
begin
  if auth.uid() is null or not exists (
    select 1
    from public.cosplayer_moderators m
    where m.user_id = auth.uid()
  ) then
    raise exception 'Only moderators can skip an active photo vote.';
  end if;
  return query select * from public.resolve_cosplayer_photo_vote(p_proposal_id, true);
end;
$$;

create or replace function public.search_cosplayer_profiles(p_query text)
returns table (
  user_id uuid,
  username text,
  display_name text,
  bio text,
  avatar_path text
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_query text := lower(btrim(p_query));
begin
  if char_length(v_query) not between 2 and 60 then
    raise exception 'Search with 2 to 60 characters.';
  end if;

  return query
  select p.user_id, p.username, p.display_name, p.bio, p.avatar_path
  from public.cosplayer_profiles p
  where p.username like '%' || v_query || '%'
     or lower(p.display_name) like '%' || v_query || '%'
  order by p.username
  limit 20;
end;
$$;

revoke all on public.cosplayer_photo_proposals from public, anon, authenticated;
grant select (
  id, name_key, display_name, current_photo_path, proposed_photo_path, created_at, expires_at, status
) on public.cosplayer_photo_proposals to anon, authenticated;

revoke all on function public.can_delete_cosplayer_photo_asset(text) from public, anon, authenticated;
revoke all on function public.save_my_profile(text, text, text, text) from public, anon, authenticated;
revoke all on function public.connect_cosplayer_mutual(uuid) from public, anon, authenticated;
revoke all on function public.get_cosplayer_mutuals() from public, anon, authenticated;
revoke all on function public.register_cosplayer_names(text[]) from public, anon, authenticated;
revoke all on function public.create_cosplayer_profile(text, text) from public, anon, authenticated;
revoke all on function public.set_cosplayer_facebook_url(text, text, text) from public, anon, authenticated;
revoke all on function public.rename_owned_cosplayer(text, text) from public, anon, authenticated;
revoke all on function public.set_cosplayer_photo(text, text, text) from public, anon, authenticated;
revoke all on function public.set_cosplayer_photo_lock(text, boolean) from public, anon, authenticated;
revoke all on function public.get_my_photo_cleanup_paths() from public, anon, authenticated;
revoke all on function public.complete_my_photo_cleanup() from public, anon, authenticated;
revoke all on function public.get_owned_cosplayer_photo_paths(text) from public, anon, authenticated;
revoke all on function public.delete_owned_cosplayer(text) from public, anon, authenticated;
revoke all on function public.request_cosplayer_claim(text) from public, anon, authenticated;
revoke all on function public.resolve_cosplayer_claim(uuid, boolean) from public, anon, authenticated;
revoke all on function public.release_cosplayer_ownership(text) from public, anon, authenticated;
revoke all on function public.send_cosplayer_message(uuid, text) from public, anon, authenticated;
revoke all on function public.mark_cosplayer_notifications_read(uuid[]) from public, anon, authenticated;
revoke all on function public.get_cosplayer_photo_vote_summary(uuid) from public, anon, authenticated;
revoke all on function public.cast_cosplayer_photo_vote(uuid, text) from public, anon, authenticated;
revoke all on function public.start_cosplayer_photo_vote(text, text) from public, anon, authenticated;
revoke all on function public.finish_cosplayer_photo_vote(uuid) from public, anon, authenticated;
revoke all on function public.skip_cosplayer_photo_vote(uuid) from public, anon, authenticated;
revoke all on function public.search_cosplayer_profiles(text) from public, anon, authenticated;

grant execute on function public.can_delete_cosplayer_photo_asset(text) to authenticated;
grant execute on function public.save_my_profile(text, text, text, text) to authenticated;
grant execute on function public.connect_cosplayer_mutual(uuid) to authenticated;
grant execute on function public.get_cosplayer_mutuals() to authenticated;
grant execute on function public.register_cosplayer_names(text[]) to authenticated;
grant execute on function public.create_cosplayer_profile(text, text) to anon, authenticated;
grant execute on function public.set_cosplayer_facebook_url(text, text, text) to authenticated;
grant execute on function public.rename_owned_cosplayer(text, text) to authenticated;
grant execute on function public.set_cosplayer_photo(text, text, text) to authenticated;
grant execute on function public.set_cosplayer_photo_lock(text, boolean) to authenticated;
grant execute on function public.get_my_photo_cleanup_paths() to authenticated;
grant execute on function public.complete_my_photo_cleanup() to authenticated;
grant execute on function public.get_owned_cosplayer_photo_paths(text) to authenticated;
grant execute on function public.delete_owned_cosplayer(text) to authenticated;
grant execute on function public.request_cosplayer_claim(text) to authenticated;
grant execute on function public.resolve_cosplayer_claim(uuid, boolean) to authenticated;
grant execute on function public.release_cosplayer_ownership(text) to authenticated;
grant execute on function public.send_cosplayer_message(uuid, text) to authenticated;
grant execute on function public.mark_cosplayer_notifications_read(uuid[]) to authenticated;
grant execute on function public.get_cosplayer_photo_vote_summary(uuid) to anon, authenticated;
grant execute on function public.cast_cosplayer_photo_vote(uuid, text) to authenticated;
grant execute on function public.start_cosplayer_photo_vote(text, text) to authenticated;
grant execute on function public.finish_cosplayer_photo_vote(uuid) to anon, authenticated;
grant execute on function public.skip_cosplayer_photo_vote(uuid) to authenticated;
grant execute on function public.search_cosplayer_profiles(text) to anon, authenticated;
