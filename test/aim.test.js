import { describe, expect, it } from 'vitest'
import { aim, MIN_PULL, MAX_PULL } from '../src/game/aim.js'

describe('aim — 당긴 만큼 세기, 당긴 반대로 방향', () => {
  it('MIN_PULL 밑으로 당기면 안 쏜다', () => {
    expect(aim(0, MIN_PULL - 1)).toBeNull()
    expect(aim(3, 4)).toBeNull()
  })

  it('곧장 아래로 당기면 곧장 위로 쏜다', () => {
    const shot = aim(0, 120)
    expect(shot.angle).toBeCloseTo(Math.PI / 2, 5)
  })

  it('왼쪽 아래로 당기면 오른쪽 위로 쏜다', () => {
    const shot = aim(-100, 100)
    expect(Math.cos(shot.angle)).toBeGreaterThan(0)
    expect(Math.sin(shot.angle)).toBeGreaterThan(0)
  })

  it('세기는 MIN_PULL 에서 0, MAX_PULL 에서 1, 그 너머도 1', () => {
    expect(aim(0, MIN_PULL).power).toBe(0)
    expect(aim(0, MAX_PULL).power).toBe(1)
    expect(aim(0, MAX_PULL * 3).power).toBe(1)
    expect(aim(0, (MIN_PULL + MAX_PULL) / 2).power).toBeCloseTo(0.5, 5)
  })

  it('아래로는 못 쏜다 — 위로 당겨도 수평보다 10도 위로 눌러 둔다', () => {
    const shot = aim(-100, -100) // 오른쪽 아래로 쏘려는 것
    expect(shot.angle).toBeCloseTo((10 * Math.PI) / 180, 5)
    const left = aim(100, -100)
    expect(left.angle).toBeCloseTo((170 * Math.PI) / 180, 5)
  })
})
