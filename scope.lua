-- scope
-- xy / ms oscilloscope
-- input / output / both
--
-- K1: MS / XY / wave
-- K2: freeze
-- K3: random cheat
-- E1: gain
-- E2: timebase
-- E3: fade
--
-- v1.3.1

engine.name = "Scope"

local N = 128

local SOURCES = {
  {name = "in",   short = "IN",
    ports = {{"crone:output_5", "crone:output_6"}}},
  {name = "out",  short = "OUT",
    ports = {{"crone:output_1", "crone:output_2"}}},
  {name = "both", short = "I+O",
    ports = {
      {"crone:output_5", "crone:output_6"},
      {"crone:output_1", "crone:output_2"},
    }},
}
local SOURCE_NAMES = {"in", "out", "both"}

local JACK_CANDIDATES = {
  {"crone:output_1", "crone:output_2"},
  {"crone:output_5", "crone:output_6"},
}

local HOPS = {1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096}
local HOP_LABELS = {
  "3ms", "5ms", "11ms", "21ms", "43ms", "85ms", "171ms", "341ms", "683ms",
  "1.4s", "2.7s", "5.5s", "11s"
}
local MODE_NAMES = {"MS", "XY", "WAVE"}
local CHEAT_NAMES = {"off", "quad", "bloom", "mirror", "kaleido", "spin"}
local CHEAT_SHORT = {"", "Q", "B", "M", "K", "S"}

local FACE_X, FACE_Y, FACE_R = 64, 32, 24
local FACE_R2 = (FACE_R - 2) * (FACE_R - 2) -- beam stays inside the ring
local SILENCE = 0.02
local HEAR = 0.004 -- boot-wait floor; below SILENCE so quiet input still starts the beam

-- ── state ────────────────────────────────────────────────
local mode = 1          -- 1 MS, 2 XY, 3 wave
local wave_hz = nil
local wave_dual = true
local frozen = false
local source_idx = 3    -- I+O
local gain = 1
local hop_idx = 4
local fade = 0
local circle_on = false
local axes_on = false
local auto_on = true
local ag = 1
local cheat = 1          -- off
local cheat_amt = 0.5
local spin_ang = 0

local CHROME_HOLD = 2.0
local CHROME_FADE = 1.2
local chrome_t = 0
local ready = false
local waiting = true

local function poke_chrome()
  if not ready or waiting then return end
  chrome_t = CHROME_HOLD + CHROME_FADE
end

local function hear(p)
  if waiting and p > HEAR then waiting = false end
end

local function dismiss_wait()
  waiting = false
end

local wave_l = {}
local wave_r = {}
for i = 1, N do wave_l[i] = 0; wave_r[i] = 0 end

local phos = {}
local ui_metro
local route_clk

-- ── JACK ─────────────────────────────────────────────────
local function route_source(idx)
  local src = SOURCES[idx]
  if src == nil then return end
  local cmds = {}
  for _, pair in ipairs(JACK_CANDIDATES) do
    cmds[#cmds + 1] = "jack_disconnect " .. pair[1] .. " SuperCollider:in_1"
    cmds[#cmds + 1] = "jack_disconnect " .. pair[2] .. " SuperCollider:in_2"
  end
  for _, pair in ipairs(src.ports) do
    cmds[#cmds + 1] = "jack_connect " .. pair[1] .. " SuperCollider:in_1"
    cmds[#cmds + 1] = "jack_connect " .. pair[2] .. " SuperCollider:in_2"
  end
  os.execute("(" .. table.concat(cmds, "; ") .. ") 2>/dev/null")
  print("scope: source " .. src.name)
end

local function phos_clear()
  phos = {}
end

-- ── phosphor ─────────────────────────────────────────────
local function phos_decay(factor)
  for k, v in pairs(phos) do
    local nv = v * factor
    if nv < 1 then phos[k] = nil else phos[k] = nv end
  end
end

local function phos_plot(x, y, add)
  x = math.floor(x + 0.5)
  y = math.floor(y + 0.5)
  if x < 0 or x > 127 or y < 8 or y > 55 then return end
  local k = x * 64 + y
  local v = (phos[k] or 0) + add
  if v > 15 then v = 15 end
  phos[k] = v
end

local function inside_face(x, y)
  local dx = x - FACE_X
  local dy = y - FACE_Y
  local d2 = dx * dx + dy * dy
  if d2 < 2.25 then return false end -- blank the origin
  return d2 <= FACE_R2
end

local function phos_line(x0, y0, x1, y1, add)
  x0, y0 = math.floor(x0 + 0.5), math.floor(y0 + 0.5)
  x1, y1 = math.floor(x1 + 0.5), math.floor(y1 + 0.5)
  local dx = math.abs(x1 - x0)
  local dy = math.abs(y1 - y0)
  if dx + dy > 140 then return end
  local sx = x0 < x1 and 1 or -1
  local sy = y0 < y1 and 1 or -1
  local err = dx - dy
  local steps = 0
  while true do
    steps = steps + 1
    if steps > 160 then break end
    phos_plot(x0, y0, add)
    if x0 == x1 and y0 == y1 then break end
    local e2 = err + err
    if e2 > -dy then
      err = err - dy
      x0 = x0 + sx
    end
    if e2 < dx then
      err = err + dx
      y0 = y0 + sy
    end
  end
end

local function phos_draw()
  for k, v in pairs(phos) do
    local br = math.floor(v)
    if br > 0 then
      screen.level(br)
      screen.pixel(math.floor(k / 64), k % 64)
      screen.fill()
    end
  end
end

-- ── scale ────────────────────────────────────────────────
local function scale()
  return gain * (auto_on and ag or 1)
end

local function peak_of(l, r)
  local p = 1e-6
  for i = 1, N do
    local a = math.abs(l[i]); if a > p then p = a end
    a = math.abs(r[i]); if a > p then p = a end
  end
  return p
end

local function tap(buf, i)
  return buf[((i - 1) % N) + 1]
end

-- display-only L/R. audio path unchanged.
local function sample(i)
  local s = scale()
  local l = wave_l[i] * s
  local r = wave_r[i] * s
  if cheat == 2 then
    -- quad: mid vs delayed mid. mono sine → ellipse
    local d = 4 + math.floor(cheat_amt * 44)
    local m = (l + r) * 0.5
    local md = (tap(wave_l, i - d) + tap(wave_r, i - d)) * 0.5 * s
    return m, md
  elseif cheat == 3 then
    -- bloom: mix delayed L into R (fake width)
    local d = 4 + math.floor(cheat_amt * 44)
    local ld = tap(wave_l, i - d) * s
    r = r * (1 - cheat_amt) + ld * cheat_amt
    return l, r
  end
  return l, r
end

-- ── init ─────────────────────────────────────────────────
function init()
  params:add_separator("s_head", "s c o p e")

  params:add_option("source", "source", SOURCE_NAMES, 3)
  params:set_action("source", function(v)
    source_idx = v
    route_source(v)
    phos_clear()
    poke_chrome()
  end)

  params:add_option("mode", "mode", {"ms", "xy", "wave"}, 1)
  params:set_action("mode", function(v)
    mode = v
    phos_clear()
    poke_chrome()
  end)

  params:add_control("gain", "gain",
    controlspec.new(0.25, 16, 'exp', 0, 1, 'x'))
  params:set_action("gain", function(v)
    gain = v
    poke_chrome()
  end)

  params:add_option("auto_gain", "auto gain", {"off", "on"}, 2)
  params:set_action("auto_gain", function(v)
    auto_on = (v == 2)
    poke_chrome()
  end)

  params:add_option("timebase", "timebase", HOP_LABELS, 4)
  params:set_action("timebase", function(v)
    hop_idx = v
    engine.hop(HOPS[v])
    poke_chrome()
  end)

  params:add_option("coupling", "coupling", {"ac", "dc"}, 1)
  params:set_action("coupling", function(v)
    if engine.dc ~= nil then engine.dc(v == 2 and 1 or 0) end
    poke_chrome()
  end)

  params:add_separator("s_disp", "display")

  params:add_option("circle", "circle", {"off", "on"}, 1)
  params:set_action("circle", function(v)
    circle_on = (v == 2)
    poke_chrome()
  end)

  params:add_option("axes", "axes", {"off", "on"}, 1)
  params:set_action("axes", function(v)
    axes_on = (v == 2)
    poke_chrome()
  end)

  params:add_control("fade", "fade",
    controlspec.new(0, 1, 'lin', 0.01, 0, ''))
  params:set_action("fade", function(v)
    fade = v
    poke_chrome()
  end)

  params:add_separator("s_cheat", "cheat")
  params:add_option("cheat", "cheat", CHEAT_NAMES, 1)
  params:set_action("cheat", function(v)
    cheat = v
  end)
  params:add_control("cheat_amt", "cheat amt",
    controlspec.new(0, 1, 'lin', 0.01, 0.5, ''))
  params:set_action("cheat_amt", function(v)
    cheat_amt = v
  end)

  math.randomseed(os.time())
  params:bang()
  ready = true
  chrome_t = 0

  route_clk = clock.run(function()
    clock.sleep(0.25)
    route_source(source_idx)
  end)

  ui_metro = metro.init()
  ui_metro.time = 1 / 15
  ui_metro.event = function()
    if norns.menu.status() == false then redraw() end
  end
  ui_metro:start()
end

function cleanup()
  if route_clk then clock.cancel(route_clk) end
  if ui_metro then ui_metro:stop() end
  route_source(1)
end

-- ── OSC ──────────────────────────────────────────────────
osc.event = function(path, args, from)
  if path ~= "/scope" then return end
  -- freeze must not block the first-audio detect or the boot wait never ends
  if frozen and not waiting then return end
  if #args < 1 + N then return end

  local phase = math.floor(args[1] or 0) % N
  local l, r = {}, {}
  for i = 0, N - 1 do
    local idx = (phase + i) % N
    l[i + 1] = args[2 + idx] or 0
    r[i + 1] = args[2 + N + idx] or 0
  end
  wave_l, wave_r = l, r

  local p = peak_of(l, r)
  hear(p)
  if frozen then return end
  local target = ag
  if p > SILENCE then
    target = util.clamp(0.55 / p, 0.2, 12)
  end
  ag = ag + (target - ag) * 0.1
end

-- ── controls ─────────────────────────────────────────────
function key(n, z)
  if z == 0 then return end
  local was_waiting = waiting
  if waiting then dismiss_wait() end
  if n ~= 3 then poke_chrome() end
  -- K2 during the wait would freeze OSC and lock the prompt forever
  if was_waiting and n == 2 then return end
  if n == 1 then
    params:set("mode", (mode % 3) + 1)
  elseif n == 2 then
    frozen = not frozen
  elseif n == 3 then
    local m
    repeat
      m = math.random(2, #CHEAT_NAMES)
    until m ~= cheat
    params:set("cheat", m)
    params:set("cheat_amt", 0.2 + math.random() * 0.75)
  end
end

function enc(n, d)
  if waiting then dismiss_wait() end
  poke_chrome()
  if n == 1 then params:delta("gain", d)
  elseif n == 2 then params:delta("timebase", d)
  elseif n == 3 then params:delta("fade", d)
  end
end

-- ── helpers ──────────────────────────────────────────────
local function rising_zero(t)
  local h = 0.03
  for i = 2, N do
    if t[i - 1] < -h and t[i] >= 0 then return i end
  end
  return 1
end

local function decay_factor()
  -- 0 = no trail (this frame only). 1 = long phosphor.
  return fade * 0.94
end

local function beam_add()
  return util.linlin(0, 1, 15, 5, fade)
end

-- ── write beam into phosphor ─────────────────────────────
-- break the stroke when a point sits outside the face so clipped
-- peaks don't park on the ring or drag a diagonal in from a corner
local function stroke_face(points)
  local add = beam_add()
  local px, py, prev
  for i = 1, #points, 2 do
    local x, y = points[i], points[i + 1]
    local ok = inside_face(x, y)
    if ok and prev then phos_line(px, py, x, y, add) end
    if ok then px, py = x, y end
    prev = ok
  end
end

local function xform_rot(pts, ang)
  local c, s = math.cos(ang), math.sin(ang)
  local out = {}
  for i = 1, #pts, 2 do
    local x = pts[i] - FACE_X
    local y = pts[i + 1] - FACE_Y
    out[i] = FACE_X + x * c - y * s
    out[i + 1] = FACE_Y + x * s + y * c
  end
  return out
end

local function xform_flip(pts, fx, fy)
  local out = {}
  for i = 1, #pts, 2 do
    out[i] = FACE_X + fx * (pts[i] - FACE_X)
    out[i + 1] = FACE_Y + fy * (pts[i + 1] - FACE_Y)
  end
  return out
end

local function stamp(pts)
  if cheat == 4 then
    stroke_face(pts)
    stroke_face(xform_flip(pts, -1, 1))
    stroke_face(xform_flip(pts, 1, -1))
    stroke_face(xform_flip(pts, -1, -1))
  elseif cheat == 5 then
    local q = math.pi * 0.5
    stroke_face(pts)
    stroke_face(xform_rot(pts, q))
    stroke_face(xform_rot(pts, q * 2))
    stroke_face(xform_rot(pts, q * 3))
  elseif cheat == 6 then
    stroke_face(xform_rot(pts, spin_ang))
  else
    stroke_face(pts)
  end
end

local function write_ms()
  local pts = {}
  for i = 1, N do
    local l, r = sample(i)
    local m = (l + r) * 0.5
    local s = (l - r) * 0.5
    pts[#pts + 1] = FACE_X + s * FACE_R
    pts[#pts + 1] = FACE_Y - m * FACE_R
  end
  stamp(pts)
end

local function write_xy()
  local pts = {}
  for i = 1, N do
    local l, r = sample(i)
    pts[#pts + 1] = FACE_X + l * FACE_R
    pts[#pts + 1] = FACE_Y - r * FACE_R
  end
  stamp(pts)
end

-- analysis traces: no cheat, AC or DC from the engine
local function sample_raw(i)
  local s = scale()
  return wave_l[i] * s, wave_r[i] * s
end

local function peak_chan(which)
  local p = 1e-6
  for i = 1, N do
    local a = math.abs(which == 1 and wave_l[i] or wave_r[i])
    if a > p then p = a end
  end
  return p
end

local function est_hz(buf)
  local h = 0.04
  local prev, n, sum = nil, 0, 0
  for i = 2, N do
    if buf[i - 1] < -h and buf[i] >= 0 then
      if prev then
        sum = sum + (i - prev)
        n = n + 1
      end
      prev = i
    end
  end
  if n < 1 then return nil end
  local sec = (sum / n) * HOPS[hop_idx] / 48000
  if sec <= 0 then return nil end
  return 1 / sec
end

local function write_wave()
  local show_l = peak_chan(1) >= SILENCE
  local show_r = peak_chan(2) >= SILENCE
  if not show_l and not show_r then
    wave_hz = nil
    return
  end
  wave_dual = show_l and show_r

  local trig_buf = {}
  for i = 1, N do
    local l, r = sample_raw(i)
    trig_buf[i] = show_l and l or r
  end
  wave_hz = est_hz(trig_buf)

  local trig = rising_zero(trig_buf)
  local start = trig - 24
  if start < 1 then start = 1 end

  local function trace(which, y0, amp)
    local count = N - start + 1
    if count < 2 then return end
    local function y_at(idx)
      local l, r = sample_raw(idx)
      local v = (which == 1) and l or r
      return util.clamp(y0 - util.clamp(v, -1, 1) * amp, 8, 55)
    end
    local px, py = 0, y_at(start)
    for i = 1, count - 1 do
      local x = math.floor(i * 127 / (count - 1))
      local y = y_at(start + i)
      if math.abs(y - py) < 50 then
        phos_line(px, py, x, y, beam_add())
      end
      px, py = x, y
    end
  end

  if wave_dual then
    trace(1, 20, 11)
    trace(2, 44, 11)
  elseif show_l then
    trace(1, 32, 22)
  else
    trace(2, 32, 22)
  end
end

-- ── grid ─────────────────────────────────────────────────
local function draw_ring(cx, cy, r)
  local x, y, err = r, 0, 1 - r
  local function p8(px, py)
    screen.pixel(cx + px, cy + py); screen.fill()
    screen.pixel(cx + py, cy + px); screen.fill()
    screen.pixel(cx - px, cy + py); screen.fill()
    screen.pixel(cx - py, cy + px); screen.fill()
    screen.pixel(cx - px, cy - py); screen.fill()
    screen.pixel(cx - py, cy - px); screen.fill()
    screen.pixel(cx + px, cy - py); screen.fill()
    screen.pixel(cx + py, cy - px); screen.fill()
  end
  while x >= y do
    p8(x, y)
    y = y + 1
    if err < 0 then
      err = err + 2 * y + 1
    else
      x = x - 1
      err = err + 2 * (y - x + 1)
    end
  end
end

local function grid_circle()
  screen.level(1)
  draw_ring(FACE_X, FACE_Y, FACE_R)
end

local function grid_ms_axes()
  screen.level(1)
  screen.move(FACE_X, FACE_Y - FACE_R)
  screen.line(FACE_X, FACE_Y + FACE_R)
  screen.stroke()
  screen.move(FACE_X - FACE_R, FACE_Y)
  screen.line(FACE_X + FACE_R, FACE_Y)
  screen.stroke()
end

local function grid_xy_axes()
  screen.level(1)
  local d = math.floor(FACE_R / math.sqrt(2) + 0.5)
  screen.move(FACE_X - d, FACE_Y - d)
  screen.line(FACE_X + d, FACE_Y + d)
  screen.stroke()
  screen.move(FACE_X + d, FACE_Y - d)
  screen.line(FACE_X - d, FACE_Y + d)
  screen.stroke()
end

local function grid_time()
  screen.level(1)
  if wave_dual then
    screen.move(0, 20); screen.line(127, 20); screen.stroke()
    screen.move(0, 44); screen.line(127, 44); screen.stroke()
  else
    screen.move(0, 32); screen.line(127, 32); screen.stroke()
  end
end

local function draw_grid()
  if mode == 3 then
    if axes_on then grid_time() end
    return
  end
  if circle_on then grid_circle() end
  if axes_on then
    if mode == 1 then grid_ms_axes() else grid_xy_axes() end
  end
end

local function chrome_bright()
  if chrome_t <= 0 then return 0 end
  if chrome_t > CHROME_FADE then return 4 end
  return math.max(1, math.floor(4 * chrome_t / CHROME_FADE + 0.5))
end

-- ── draw ─────────────────────────────────────────────────
function redraw()
  if chrome_t > 0 then
    chrome_t = chrome_t - 1 / 15
    if chrome_t < 0 then chrome_t = 0 end
  end

  if not frozen and not waiting then
    if cheat == 6 then
      spin_ang = spin_ang + 0.03 + cheat_amt * 0.18
    end
    phos_decay(decay_factor())
    if peak_of(wave_l, wave_r) >= SILENCE then
      if mode == 1 then write_ms()
      elseif mode == 2 then write_xy()
      else write_wave() end
    end
  end

  screen.clear()
  screen.aa(0)

  if waiting then
    screen.font_size(8)
    screen.level(4)
    screen.move(64, 28)
    screen.text_center("waiting for audio")
    screen.move(64, 40)
    screen.text_center("or play the tape")
    screen.update()
    return
  end

  draw_grid()

  phos_draw()

  local br = chrome_bright()
  if br > 0 then
    screen.aa(0)
    screen.font_size(8)
    screen.level(br)
    screen.move(0, 6)
    screen.text(SOURCES[source_idx].short)
    screen.move(128, 6)
    screen.text_right(MODE_NAMES[mode])

    screen.level(math.max(1, br - 1))
    screen.move(0, 63)
    screen.text(HOP_LABELS[hop_idx])
    if mode == 3 and wave_hz then
      screen.move(64, 63)
      if wave_hz >= 20 then
        screen.text_center(string.format("%.0fHz", wave_hz))
      else
        screen.text_center(string.format("%.2fs", 1 / wave_hz))
      end
    elseif cheat > 1 then
      screen.move(36, 63)
      screen.text(CHEAT_SHORT[cheat])
    end
    screen.move(128, 63)
    local gtxt = string.format("%.1fx", scale())
    if auto_on then gtxt = "A " .. gtxt end
    screen.text_right(gtxt)
  end

  if frozen then
    screen.level(15)
    screen.move(64, 6)
    screen.text_center("*")
  end

  screen.update()
end
