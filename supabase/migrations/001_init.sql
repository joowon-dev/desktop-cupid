-- 바탕화면 큐피트 — 서버.
--
-- 로그인이 없다. 처음 켜면 cupid_register 가 계정과 「비밀 열쇠」를 만들어 주고, 그 열쇠가 곧 복구 코드다.
-- 서버에는 열쇠의 해시만 있다. 모든 일은 열쇠를 받는 SECURITY DEFINER 함수로 하고, 표는 RLS 로 잠가 둔다
-- (정책이 하나도 없다 — anon 키로는 표를 직접 읽지도 쓰지도 못한다).
--
-- 받기: 쪽지가 들어오거나 읽히면 트리거가 받는 사람의 inbox 토큰 채널로 「쪽지 id 만」 브로드캐스트한다.
-- 앱은 id 를 받으면 cupid_note 로 가져온다. 토큰이 새도 글은 안 샌다.

-- ── 표 ─────────────────────────────────────────────────────────────

create table public.profiles (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 20),
  friend_code text not null unique,
  secret_hash text not null unique,
  inbox       text not null unique,
  tries       int not null default 0,          -- 친구 코드 넣기 시도(한 시간 창)
  tries_since timestamptz not null default now(),
  created_at  timestamptz not null default now()
);

create table public.friendships (
  a          uuid not null references public.profiles(id) on delete cascade,
  b          uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (a, b),
  check (a <> b)
);
create index friendships_b on public.friendships (b);

create table public.notes (
  id         uuid primary key default gen_random_uuid(),
  sender     uuid not null references public.profiles(id) on delete cascade,
  recipient  uuid not null references public.profiles(id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 200),
  carrier    text not null default 'arrow',     -- 무엇에 실려 왔나. 첫 버전은 언제나 arrow
  launch     jsonb not null default '{}'::jsonb, -- 탈것마다 필요한 값(화살은 power·angle)
  created_at timestamptz not null default now(),
  opened_at  timestamptz
);
create index notes_inbox on public.notes (recipient, created_at) where opened_at is null;
create index notes_sent on public.notes (sender, created_at);
create index notes_pair on public.notes (recipient, sender, created_at);

-- 유료 탈것을 가진 사람. 지금은 비어 있다 — 결제가 생기면 여기에 넣는다.
create table public.owned_carriers (
  user_id     uuid not null references public.profiles(id) on delete cascade,
  carrier     text not null,
  acquired_at timestamptz not null default now(),
  primary key (user_id, carrier)
);

alter table public.profiles enable row level security;
alter table public.friendships enable row level security;
alter table public.notes enable row level security;
alter table public.owned_carriers enable row level security;

-- ── 안에서만 쓰는 것 ───────────────────────────────────────────────

-- 헷갈리는 글자(0 O 1 I L)를 뺀 31자에서 n 자.
create function public.cupid_rand(n int) returns text
language sql volatile set search_path = public, extensions as $$
  select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789', 1 + (get_byte(b, i) % 31), 1), '')
  from (select extensions.gen_random_bytes(n) as b) r, generate_series(0, n - 1) as i
$$;

create function public.cupid_hash(secret text) returns text
language sql immutable set search_path = public, extensions as $$
  select encode(sha256(convert_to(upper(secret), 'UTF8')), 'hex')
$$;

create function public.cupid_auth(secret text) returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare me uuid;
begin
  select id into me from profiles where secret_hash = cupid_hash(secret);
  if me is null then raise exception 'bad_secret' using errcode = 'P0001'; end if;
  return me;
end $$;

create function public.cupid_clean_name(name text) returns text
language plpgsql immutable set search_path = public as $$
declare out text := btrim(regexp_replace(coalesce(name, ''), '\s+', ' ', 'g'));
begin
  if char_length(out) < 1 or char_length(out) > 20 then raise exception 'bad_name' using errcode = 'P0001'; end if;
  return out;
end $$;

create function public.cupid_new_secret_text() returns text
language sql volatile set search_path = public as $$
  select substr(s, 1, 4) || '-' || substr(s, 5, 4) || '-' || substr(s, 9, 4) || '-' || substr(s, 13, 4)
  from (select cupid_rand(16) as s) r
$$;

create function public.cupid_note_json(n public.notes) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', n.id, 'from', n.sender, 'to', n.recipient,
    'fromName', (select name from profiles where id = n.sender),
    'body', n.body, 'carrier', n.carrier, 'launch', n.launch,
    'at', n.created_at, 'opened', n.opened_at)
$$;

-- ── 계정 ───────────────────────────────────────────────────────────

create function public.cupid_register(name text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare
  secret text := cupid_new_secret_text();
  code text;
  row profiles;
begin
  loop
    code := 'CUPID-' || cupid_rand(6);
    exit when not exists (select 1 from profiles where friend_code = code);
  end loop;
  insert into profiles (name, friend_code, secret_hash, inbox)
  values (cupid_clean_name(name), code, cupid_hash(secret), cupid_rand(24))
  returning * into row;
  return jsonb_build_object('id', row.id, 'name', row.name, 'code', row.friend_code, 'inbox', row.inbox, 'secret', secret);
end $$;

create function public.cupid_me(secret text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', id, 'name', name, 'code', friend_code, 'inbox', inbox)
  from profiles where id = cupid_auth(secret)
$$;

create function public.cupid_rename(secret text, name text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
begin
  update profiles set name = cupid_clean_name(cupid_rename.name) where id = cupid_auth(secret);
  return cupid_me(secret);
end $$;

-- 새 친구 코드. 옛 코드로는 더 못 맺는다(맺은 친구는 그대로).
create function public.cupid_new_code(secret text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare code text; me uuid := cupid_auth(secret);
begin
  loop
    code := 'CUPID-' || cupid_rand(6);
    exit when not exists (select 1 from profiles where friend_code = code);
  end loop;
  update profiles set friend_code = code where id = me;
  return cupid_me(secret);
end $$;

-- 새 복구 코드(= 새 열쇠). 옛 열쇠를 쓰던 다른 기기는 그 순간부터 못 쓴다.
create function public.cupid_new_secret(secret text) returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare fresh text := cupid_new_secret_text(); me uuid := cupid_auth(secret);
begin
  update profiles set secret_hash = cupid_hash(fresh) where id = me;
  return cupid_me(fresh) || jsonb_build_object('secret', fresh);
end $$;

create function public.cupid_delete_account(secret text) returns boolean
language plpgsql volatile security definer set search_path = public as $$
begin
  delete from profiles where id = cupid_auth(secret);
  return true;
end $$;

-- ── 친구 ───────────────────────────────────────────────────────────

-- 코드를 넣으면 바로 양쪽 목록에 들어간다. 요청·수락은 없다 — 코드를 준 것이 곧 허락이다.
-- 코드 맞히기를 막으려고 한 시간에 30번까지만 넣어 볼 수 있다.
create function public.cupid_add_friend(secret text, code text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
  me uuid := cupid_auth(secret);
  mine profiles;
  other profiles;
begin
  select * into mine from profiles where id = me for update;
  if mine.tries_since < now() - interval '1 hour' then
    update profiles set tries = 0, tries_since = now() where id = me;
    mine.tries := 0;
  end if;
  if mine.tries >= 30 then raise exception 'too_many_tries' using errcode = 'P0001'; end if;
  update profiles set tries = tries + 1 where id = me;

  select * into other from profiles where friend_code = upper(btrim(code));
  if other.id is null then raise exception 'no_such_code' using errcode = 'P0001'; end if;
  if other.id = me then raise exception 'own_code' using errcode = 'P0001'; end if;
  insert into friendships (a, b) values (me, other.id), (other.id, me) on conflict do nothing;
  return jsonb_build_object('id', other.id, 'name', other.name);
end $$;

create function public.cupid_remove_friend(secret text, friend uuid) returns boolean
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := cupid_auth(secret);
begin
  delete from friendships where (a = me and b = friend) or (a = friend and b = me);
  return true;
end $$;

create function public.cupid_friends(secret text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name) order by p.name), '[]'::jsonb)
  from friendships f join profiles p on p.id = f.b
  where f.a = cupid_auth(secret)
$$;

-- ── 쪽지 ───────────────────────────────────────────────────────────

create function public.cupid_send(secret text, recipient uuid, body text, carrier text, launch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
  me uuid := cupid_auth(secret);
  kind text := coalesce(nullif(carrier, ''), 'arrow');
  text_ text := btrim(coalesce(body, ''));
  row notes;
begin
  if not exists (select 1 from friendships where a = me and b = recipient) then
    raise exception 'not_friends' using errcode = 'P0001';
  end if;
  if kind <> 'arrow' and not exists (select 1 from owned_carriers where user_id = me and owned_carriers.carrier = kind) then
    raise exception 'carrier_not_owned' using errcode = 'P0001';
  end if;
  if char_length(text_) < 1 or char_length(text_) > 200 then raise exception 'bad_body' using errcode = 'P0001'; end if;
  if (select count(*) from notes where sender = me and created_at > now() - interval '1 hour') >= 60 then
    raise exception 'too_many_notes' using errcode = 'P0001';
  end if;
  insert into notes (sender, recipient, body, carrier, launch)
  values (me, recipient, text_, kind, coalesce(launch, '{}'::jsonb))
  returning * into row;
  return cupid_note_json(row);
end $$;

-- 아직 안 뽑은 화살들. 먼저 온 것부터.
create function public.cupid_unread(secret text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(cupid_note_json(n) order by n.created_at), '[]'::jsonb)
  from (select * from notes where recipient = cupid_auth(secret) and opened_at is null
        order by created_at limit 200) n
$$;

create function public.cupid_note(secret text, id uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select cupid_note_json(n) from notes n
  where n.id = cupid_note.id and cupid_auth(secret) in (n.sender, n.recipient)
$$;

-- 그 친구와 주고받은 최근 50개, 새것이 위.
create function public.cupid_history(secret text, friend uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  with me as (select cupid_auth(secret) as id)
  select coalesce(jsonb_agg(cupid_note_json(n) order by n.created_at desc), '[]'::jsonb)
  from (select notes.* from notes, me
        where (sender = me.id and recipient = friend) or (sender = friend and recipient = me.id)
        order by created_at desc limit 50) n
$$;

create function public.cupid_open(secret text, id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := cupid_auth(secret); row notes;
begin
  update notes set opened_at = now()
  where notes.id = cupid_open.id and recipient = me and opened_at is null;
  select * into row from notes where notes.id = cupid_open.id and recipient = me;
  if row.id is null then return null; end if;
  return cupid_note_json(row);
end $$;

-- ── 알림 ───────────────────────────────────────────────────────────

create function public.cupid_notify() returns trigger
language plpgsql security definer set search_path = public, realtime as $$
begin
  if tg_op = 'INSERT' then
    perform realtime.send(jsonb_build_object('id', new.id), 'note',
      'inbox:' || (select inbox from profiles where id = new.recipient), false);
  elsif old.opened_at is null and new.opened_at is not null then
    -- 받은 사람의 다른 기기(화살을 뽑는다)와 보낸 사람(읽음 표시)에게.
    perform realtime.send(jsonb_build_object('id', new.id), 'opened',
      'inbox:' || (select inbox from profiles where id = new.recipient), false);
    perform realtime.send(jsonb_build_object('id', new.id), 'opened',
      'inbox:' || (select inbox from profiles where id = new.sender), false);
  end if;
  return new;
end $$;

create trigger notes_notify after insert or update of opened_at on public.notes
for each row execute function public.cupid_notify();

-- ── 누가 무엇을 부르나 ─────────────────────────────────────────────

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.cupid_register(text), public.cupid_me(text), public.cupid_rename(text, text),
  public.cupid_new_code(text), public.cupid_new_secret(text), public.cupid_delete_account(text),
  public.cupid_add_friend(text, text), public.cupid_remove_friend(text, uuid), public.cupid_friends(text),
  public.cupid_send(text, uuid, text, text, jsonb), public.cupid_unread(text), public.cupid_note(text, uuid),
  public.cupid_history(text, uuid), public.cupid_open(text, uuid)
to anon, authenticated;
