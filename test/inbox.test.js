import { describe, expect, it } from 'vitest'
import { createInbox, LIMIT } from '../src/game/inbox.js'
import { normalizeCode, normalizeSecret } from '../src/game/codes.js'

const note = (id) => ({ id, body: `n${id}` })

describe('inbox — 꽂힌 화살과 화살통', () => {
  it('LIMIT 은 20', () => expect(LIMIT).toBe(20))

  it('같은 쪽지가 두 번 와도 하나다(처음 가져오기와 실시간이 겹칠 때)', () => {
    const box = createInbox()
    expect(box.add(note('a'))).toBe('new')
    expect(box.add(note('a'))).toBe('dup')
    expect(box.visible()).toHaveLength(1)
  })

  it('21번째는 화면이 아니라 화살통으로', () => {
    const box = createInbox()
    const results = []
    for (let i = 0; i < 21; i++) results.push(box.add(note(String(i))))
    expect(results.slice(0, 20).every((r) => r === 'new')).toBe(true)
    expect(results[20]).toBe('quiver')
    expect(box.visible()).toHaveLength(20)
    expect(box.overflow()).toBe(1)
  })

  it('하나 뽑으면 화살통에서 먼저 온 것이 올라온다', () => {
    const box = createInbox()
    for (let i = 0; i < 22; i++) box.add(note(String(i)))
    expect(box.remove('3')).toEqual(note('20'))
    expect(box.visible().map((n) => n.id)).toContain('20')
    expect(box.visible().map((n) => n.id)).not.toContain('21')
    expect(box.overflow()).toBe(1)
  })

  it('없는 것을 뽑으면 아무 일도 없다', () => {
    const box = createInbox()
    box.add(note('a'))
    expect(box.remove('zzz')).toBeNull()
    expect(box.has('a')).toBe(true)
    box.remove('a')
    expect(box.has('a')).toBe(false)
    expect(box.add(note('a'))).toBe('new') // 뽑은 뒤 다시 오면(다른 기기 등) 새것으로 받는다
  })
})

describe('codes', () => {
  it('친구 코드: 소문자·공백·하이픈 없이 넣어도 맞춘다', () => {
    expect(normalizeCode('CUPID-7K2Q9X')).toBe('CUPID-7K2Q9X')
    expect(normalizeCode(' cupid 7k2q9x ')).toBe('CUPID-7K2Q9X')
    expect(normalizeCode('7k2q9x')).toBe('CUPID-7K2Q9X')
    expect(normalizeCode('cupid-7k2-q9x')).toBe('CUPID-7K2Q9X')
  })

  it('친구 코드: 길이가 틀리거나 쓰지 않는 글자(0 O 1 I L)가 있으면 null', () => {
    expect(normalizeCode('CUPID-7K2Q9')).toBeNull()
    expect(normalizeCode('CUPID-7K2Q9XX')).toBeNull()
    expect(normalizeCode('CUPID-0K2Q9X')).toBeNull()
    expect(normalizeCode('CUPID-IK2Q9X')).toBeNull()
    expect(normalizeCode('')).toBeNull()
  })

  it('복구 코드: 넷씩 끊어 맞춘다', () => {
    expect(normalizeSecret('xkf999wbkh8ayyx2')).toBe('XKF9-99WB-KH8A-YYX2')
    expect(normalizeSecret('XKF9 99WB KH8A YYX2')).toBe('XKF9-99WB-KH8A-YYX2')
    expect(normalizeSecret('XKF9-99WB-KH8A')).toBeNull()
    expect(normalizeSecret('OKF9-99WB-KH8A-YYX2')).toBeNull()
  })
})
