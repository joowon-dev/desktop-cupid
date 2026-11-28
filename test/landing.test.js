import { describe, expect, it } from 'vitest'
import { landing, MARGIN } from '../src/game/landing.js'
import { rng } from '../src/game/rng.js'

const room = { x: 0, y: 25, w: 1440, h: 800 } // 메뉴 막대 밑
const deg = (d) => (d * Math.PI) / 180

describe('landing — 어디서 들어와 어디에 꽂히나', () => {
  it('오른쪽으로 쏘면 왼쪽에서, 왼쪽으로 쏘면 오른쪽에서 들어온다', () => {
    expect(landing({ power: 0.5, angle: deg(40), seed: 'a', room }).side).toBe('left')
    expect(landing({ power: 0.5, angle: deg(140), seed: 'a', room }).side).toBe('right')
  })

  it('거의 수직이면 위에서 떨어진다', () => {
    expect(landing({ power: 0.5, angle: deg(88), seed: 'a', room }).side).toBe('top')
  })

  it('세게 쏠수록 들어온 가장자리에서 더 깊이 꽂힌다', () => {
    for (const seed of ['a', 'b', 'c', 'd']) {
      const weak = landing({ power: 0.1, angle: deg(30), seed, room })
      const strong = landing({ power: 0.9, angle: deg(30), seed, room })
      expect(strong.to.x - room.x).toBeGreaterThan(weak.to.x - room.x + 600)

      const weakR = landing({ power: 0.1, angle: deg(150), seed, room })
      const strongR = landing({ power: 0.9, angle: deg(150), seed, room })
      expect(room.x + room.w - strongR.to.x).toBeGreaterThan(room.x + room.w - weakR.to.x + 600)

      const weakT = landing({ power: 0.1, angle: deg(90), seed, room })
      const strongT = landing({ power: 0.9, angle: deg(90), seed, room })
      expect(strongT.to.y).toBeGreaterThan(weakT.to.y + 300)
    }
  })

  it('세기 0 은 가장자리 근처(너비의 15% 안), 1 은 반대쪽 가까이(80% 너머)', () => {
    const near = landing({ power: 0, angle: deg(30), seed: 'x', room })
    const far = landing({ power: 1, angle: deg(30), seed: 'x', room })
    expect(near.to.x).toBeLessThan(room.x + room.w * 0.15)
    expect(far.to.x).toBeGreaterThan(room.x + room.w * 0.8)
  })

  it('같은 쪽지는 언제나 같은 자리', () => {
    const a = landing({ power: 0.6, angle: deg(50), seed: 'note-1', room })
    const b = landing({ power: 0.6, angle: deg(50), seed: 'note-1', room })
    expect(b).toEqual(a)
    const c = landing({ power: 0.6, angle: deg(50), seed: 'note-2', room })
    expect(c.to).not.toEqual(a.to)
  })

  it('어떤 세기·각도·화면이든 room 안(여백 MARGIN)에 꽂힌다', () => {
    const rooms = [room, { x: 0, y: 25, w: 1280, h: 700 }, { x: 100, y: 0, w: 600, h: 400 }]
    for (const r of rooms) {
      for (let i = 0; i < 300; i++) {
        const power = (i % 11) / 10
        const angle = deg(10 + ((i * 7) % 161))
        const out = landing({ power, angle, seed: `s${i}`, room: r })
        expect(out.to.x).toBeGreaterThanOrEqual(r.x + MARGIN)
        expect(out.to.x).toBeLessThanOrEqual(r.x + r.w - MARGIN)
        expect(out.to.y).toBeGreaterThanOrEqual(r.y + MARGIN)
        expect(out.to.y).toBeLessThanOrEqual(r.y + r.h - MARGIN)
      }
    }
  })

  it('이미 꽂힌 화살 바로 위(60px 안)는 피한다', () => {
    const first = landing({ power: 0.5, angle: deg(30), seed: 'same', room })
    const second = landing({ power: 0.5, angle: deg(30), seed: 'same', room, taken: [first.to] })
    expect(Math.hypot(second.to.x - first.to.x, second.to.y - first.to.y)).toBeGreaterThanOrEqual(60)
  })

  it('날아오는 길은 화면 밖에서 시작해 꽂히는 자리에서 끝난다', () => {
    const out = landing({ power: 0.5, angle: deg(30), seed: 'p', room })
    const first = out.frames[0], last = out.frames[out.frames.length - 1]
    expect(first.x).toBeLessThan(room.x)
    expect(last.x).toBeCloseTo(out.to.x, 5)
    expect(last.y).toBeCloseTo(out.to.y, 5)
    expect(out.frames.length).toBeGreaterThanOrEqual(12)
    expect(out.duration).toBeGreaterThan(0)
  })

  it('오른쪽에서 들어오면 화살촉이 왼쪽을 본다', () => {
    const out = landing({ power: 0.5, angle: deg(150), seed: 'p', room })
    expect(Math.cos((out.tilt * Math.PI) / 180)).toBeLessThan(0)
  })
})

describe('rng', () => {
  it('같은 씨는 같은 수열, 0 이상 1 미만', () => {
    const a = rng('hello'), b = rng('hello')
    for (let i = 0; i < 50; i++) {
      const x = a()
      expect(x).toBe(b())
      expect(x).toBeGreaterThanOrEqual(0)
      expect(x).toBeLessThan(1)
    }
    expect(rng('hello')()).not.toBe(rng('world')())
  })
})
