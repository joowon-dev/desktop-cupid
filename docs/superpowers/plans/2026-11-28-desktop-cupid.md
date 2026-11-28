# 바탕화면 큐피트 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 쪽지를 활로 쏘면 친구 바탕화면에 세기만큼 깊이 꽂히고, 누르면 펼쳐지는 맥(다음에 윈도우) 오버레이 채팅 앱.

**Architecture:** 주 화면 전체를 덮는 투명 패널 하나에 웹뷰 하나. 쪽지 카드·친구 카드·활·꽂힌 화살이 전부 그 웹뷰 안에 있고,
렌더러가 「마우스를 받을 네모들」을 셸에 알려 주면 셸이 그 위에서만 창이 마우스를 받게 한다(트리의 방법). 글을 쓸 때만 패널이 키보드를 받는다.
서버는 Supabase — 표는 RLS 로 잠그고 모든 일을 `SECURITY DEFINER` 함수(RPC)로 한다. 받기는 DB 트리거의 `realtime.send` 브로드캐스트.

**Tech Stack:** Swift + WKWebView, 순수 ES 모듈, supabase-js(UMD, 앱에 담음), vitest, Postgres(Supabase).

**Spec:** `docs/superpowers/specs/2026-11-28-desktop-cupid-design.md`

## 설계에서 바꾼 것 (만들면서 정함)
- **익명 로그인 대신 「비밀 열쇠」.** 익명 로그인은 대시보드에서 켜야 하는데 여기서 켤 길이 없고, 복구 코드를 따로 붙이는 것보다
  단순하다. 처음 켜면 서버가 계정과 **비밀 열쇠**(`XXXX-XXXX-XXXX-XXXX`)를 만들어 주고, 그것이 곧 **복구 코드**다. 모든 RPC 가 열쇠를 받는다
  (서버에는 해시만). 열쇠는 맥 키체인에 둔다. 「복구 코드 새로 받기」를 하면 옛 열쇠를 쓰던 다른 기기는 로그아웃된다.
- 받기는 `postgres_changes` 가 아니라 **브로드캐스트**: 사람마다 추측할 수 없는 `inbox` 토큰이 있고, 쪽지가 들어오거나 읽히면 트리거가
  `inbox:<토큰>` 으로 **쪽지 id 만** 보낸다. 앱은 id 를 받으면 RPC 로 가져온다(토큰이 새도 글은 안 샌다).

## Global Constraints
- 쪽지 200자, 이름 20자, 한 사람이 한 시간에 60발, 화면에 꽂힌 화살 20개(넘으면 「+N」), 주고받은 쪽지 최근 50개.
- 친구 코드 `CUPID-` + 6자, 글자는 `ABCDEFGHJKMNPQRSTUVWXYZ23456789`(0 O 1 I L 없음).
- `src/game/` 은 `window`·`document`·`Date.now()`·`Math.random()` 금지.
- 가만히 있을 때 그리지 않는다 — 날아오는 길은 `element.animate` 하나.
- 셸에 넣는 JS 는 `jsLiteral` 로 직렬화.
- 서버 주소·키는 `src/config.json` 에서 읽는다.

## Review Focus
1. 오프라인이던 친구가 켜면 밀린 화살이 **한 번씩만** 날아 들어온다(브로드캐스트 + 처음 가져오기가 겹쳐도 중복 없음) → `inbox.test.js` 「같은 쪽지 두 번 = 하나」.
2. 화살 20개를 넘게 받아도 화면이 덮이지 않는다 → `inbox.test.js` 「21번째는 화살통」.
3. 화면 크기가 작거나(1280×800) 메뉴 막대·독이 있어도 꽂히는 자리가 그 안 → `landing.test.js` 「어떤 세기·각도든 room 안」.
4. 활을 살짝만 당기면 안 쏜다 → `aim.test.js` 「MIN_PULL 밑은 null」.
5. 코드를 소문자·공백·하이픈 없이 넣어도 맺어진다 → `codes.test.js` 「normalize」.

---

### Task 1: 서버 스키마와 RPC
**Files:** Create `supabase/migrations/001_init.sql`
- 표: `profiles(id uuid pk, name, friend_code unique, secret_hash unique, inbox unique, created_at)`, `friendships(a,b,created_at, pk(a,b))`,
  `notes(id uuid, sender, recipient, body check ≤200, carrier default 'arrow', launch jsonb, created_at, opened_at)`, `owned_carriers(user_id, carrier, acquired_at)`.
  RLS 켜고 정책 없음(anon 은 표를 직접 못 만진다).
- 함수(전부 `security definer`, `search_path = public`): `cupid_register(name) → {id, secret, code, inbox, name}`, `cupid_me(secret)`,
  `cupid_rename(secret, name)`, `cupid_new_code(secret)`, `cupid_new_secret(secret)`, `cupid_add_friend(secret, code)`,
  `cupid_remove_friend(secret, friend)`, `cupid_friends(secret)`, `cupid_send(secret, to, body, carrier, launch) → note`,
  `cupid_unread(secret)`, `cupid_note(secret, id)`, `cupid_history(secret, friend)`, `cupid_open(secret, id)`, `cupid_delete_account(secret)`.
- 트리거: notes insert → `realtime.send({id}, 'note', 'inbox:'||받는이 inbox, false)`, opened_at 이 찍히면 `'opened'`.
- [ ] 적용 → `execute_sql` 로 두 계정을 만들어 맺고 쏘고 읽어 본다 → 61번째 발이 거절되는지 → 보안 어드바이저 확인 → 커밋.

### Task 2: 조준과 꽂히는 자리 (순수)
**Files:** `src/game/aim.js`, `src/game/landing.js`, `src/game/rng.js`, `test/aim.test.js`, `test/landing.test.js`
- `aim(dx, dy) → {power 0..1, angle rad, pull px} | null` — 당긴 벡터의 반대가 쏘는 방향. `MIN_PULL = 24`, `MAX_PULL = 220`.
- `landing({power, angle, seed, screen:{w,h}, room:{x,y,w,h}, taken:[{x,y}]}) → {side, from:{x,y}, to:{x,y}, tilt, frames:[{x,y,rot}]}`.
  side: 쏜 방향 x>0 → 'left'에서, x<0 → 'right'에서, 거의 수직(|x|<0.2) → 'top'. 깊이 = 가장자리에서 room 너비의 8%~88% 를 세기로.
  흔들림 ±6%. taken 과 60px 안이면 옆으로 민다. `rng(seedString)` 은 문자열 해시 → mulberry32.
- 테스트: 세기 0.1 보다 0.9 가 더 깊다 · 오른쪽으로 쏘면 왼쪽에서 들어온다 · 같은 씨 = 같은 자리 · 어떤 값이든 room 안 · taken 피함 · MIN_PULL 밑은 null.

### Task 3: 코드와 받은 화살 상태 (순수)
**Files:** `src/game/codes.js`, `src/game/inbox.js`, `test/codes.test.js`, `test/inbox.test.js`
- `normalizeCode(text) → 'CUPID-XXXX' | null`, `normalizeSecret(text) → 'XXXX-XXXX-XXXX-XXXX' | null`.
- `createInbox() → {add(note) → 'new'|'dup', remove(id), visible(): note[], overflow(): number}` — 먼저 온 20개가 화면, 나머지는 화살통.
  뽑으면 화살통에서 하나 올라온다.

### Task 4: 서버 층
**Files:** `src/net/server.js`(supabase-js RPC + 브로드캐스트 채널), `src/net/fake.js`(브라우저용 가짜 친구 — 쏜 것이 1.2초 뒤 내 화면으로), `src/vendor/supabase.js`, `src/config.json`
- 둘 다 같은 꼴: `connect({onNote, onOpened}) → api` 이고 api 는 `me, register(name), rename, friends, addFriend(code), removeFriend(id), send(to, body, launch), unread(), note(id), history(friend), open(id), newCode, newSecret, restore(secret), deleteAccount`.

### Task 5: 화면
**Files:** `src/renderer/index.html`, `app.js`, `ui.js`, `bow.js`, `style.css`, `src/carriers/arrow.js`, `src/carriers/index.js`
- 카드: 처음(이름) · 친구(목록·내 코드·추가) · 쪽지 쓰기(+주고받은 쪽지) · 펼친 쪽지 · 복구 코드. 활: 화면 아래 가운데, 끌어 당김.
- 셸에 `setHits(rects)`·`wantKeyboard(bool)`·`capture(bool)` 을 알린다. 브라우저에서는 가짜 친구로 돈다.

### Task 6: 맥 셸
**Files:** `mac/Sources/main.swift`, `mac/build.sh`, `mac/Info.plist`, `package.json`
- 트리의 셸에서: 패널·스킴 핸들러·브리지·메뉴·업데이트·제거·로그인 항목. 바뀐 것: 창은 주 화면 전체, 마우스는 웹뷰로 그대로 보낸다,
  `wantKeyboard` 면 패널이 키 창이 된다, 열쇠는 키체인, 소리, 메뉴(쏘기·친구·복구 코드·숨기기·계정 지우기).

### Task 7: 띄워서 쏴 보기 → 문서(CLAUDE.md, README, 상위 CLAUDE.md 표·play) → 커밋
### Task 8: 윈도우 셸 (다음 단계 — 이 계획에서는 컴파일까지)
