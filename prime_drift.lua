-- prime drift
-- four tape loops of prime
-- length, drifting in stereo
--
-- E1 feedback
-- E2 blur (cross-feedback)
-- E3 speed (tape speed %)
-- K2 record on/off
-- K3 reverse
-- hold K1:
--   E1 space, E2 drift,
--   E3 tone, K2 freeze,
--   K3 clear
-- arc: rings 1-3 as E1-E3,
-- ring 4 record level
-- (K1: chaos), push: record
--
-- source: a sound file
-- (default) or the input.
-- more in PARAMS
-- (size is there).

-- How it works
-- Four softcut voices are tape loops. Each one plays and records over
-- itself, so the loop length is the "delay" and feedback is the overdub
-- level. Every length is rounded to a prime number of samples, so the
-- loops share no common factor and only line up again after a very long
-- time: the mix never repeats audibly.
-- Voices 1 and 2 record the left side of the source, 3 and 4 the right.
-- Blur sends each loop into its partner on the other side (1<->3, 2<->4)
-- as a rotation: self = fb*cos, cross = +fb*sin one way and -fb*sin the
-- other, so turning blur up mixes without adding energy.
-- Drift moves each loop's pan with its own slow LFO, never across the
-- centre, so pitch never wobbles. A slow Lorenz attractor (smooth chaos)
-- bends the LFO rates, and the whole field sways on two prime periods.
-- Voices 5 and 6 play the source file (left, right) into the loops.
-- Space (the space library, in dust/code/space) is one knob over norns' system reverb: more
-- send, a longer and darker tail and later reflections together. It puts
-- the user's reverb settings back when the script stops.

-- the shared space library: ;install https://github.com/mattbx/space
local found, Space = pcall(include, "space/lib/space")
if not found then
  error("prime_drift needs the space library: ;install https://github.com/mattbx/space")
end

local SR = 48000
local NUM = 4

-- loop lengths in seconds per size, rounded to prime sample counts at init
local LEN_S = {
  {1.213, 1.399, 1.531, 1.687},
  {3.917, 4.603, 5.231, 5.879},
  {9.787, 11.069, 12.413, 13.711},
}
local BUF = {1, 1, 2, 2}          -- buffer per loop
local IN_CH = {1, 1, 2, 2}        -- source side per loop
local START = {1, 20, 1, 20}      -- loop start, seconds (room for 18 s each)
local PARTNER = {3, 4, 1, 2}
local BASE_PAN = {-0.8, 0.4, -0.4, 0.8}
local LFO_HZ = {0.047, 0.071, 0.089, 0.109}

-- a loop every norns ships with; pick any file in PARAMS
local DEFAULT_FILE = _path.audio .. "tehn/whirl1.aif"
local FILE_START = 60             -- source file region in both buffers
local FILE_MAX = 60               -- seconds of file kept
local SRC_L, SRC_R = 5, 6         -- file player voices

local len = {}                    -- len[size][i] in seconds (prime samples)
local primes = {}                 -- primes[size][i] sample counts
local phase = {0, 0, 0, 0}
local lfo_ph = {0, 0.25, 0.5, 0.75}
local lx, ly, lz = 0.1, 0.0, 20.0 -- Lorenz state
local chaos_a, chaos_b = 0, 0
local sway_t = 0
local alt = false
local file_len = 0
local file_rate = 1
local msg, msg_time = "", 0
local clearing = false
local turn_row, turn_time = 0, -10 -- which encoder moved last, for the screen
local space

-- arc: rings 1-3 do what E1-E3 do (K1 layer too), ring 4 is an extra knob.
-- Ring n also shows loop n going round, with a tail as long as on screen.
local g_arc = arc.connect()
local ARC_MAIN = {"feedback", "blur", "tempo", "rec_level"}
local ARC_ALT = {"space", "drift", "tone", "chaos"}
local ARC_TURN = 1024              -- arc counts in one full turn
local arc_acc = 0                  -- speed is whole %, so collect the counts
local arc_turned = {-10, -10, -10, -10}

local function is_prime(n)
  if n < 2 then return false end
  if n % 2 == 0 then return n == 2 end
  local d = 3
  while d * d <= n do
    if n % d == 0 then return false end
    d = d + 2
  end
  return true
end

local function nearest_prime(n)
  local k = 0
  while true do
    if is_prime(n + k) then return n + k end
    if n - k > 2 and is_prime(n - k) then return n - k end
    k = k + 1
  end
end

local function note(s)
  msg, msg_time = s, util.time()
end

local function cur_size() return params:get("size") end

local function set_loops()
  local s = cur_size()
  for i = 1, NUM do
    softcut.loop_start(i, START[i])
    softcut.loop_end(i, START[i] + len[s][i])
  end
end

local function set_rates()
  local r = 1 + params:get("tempo") / 100
  if params:get("reverse") == 1 then r = -r end
  for i = 1, NUM do softcut.rate(i, r) end
end

-- feedback matrix. exact: pre_level keeps the loop sample-exact.
-- worn: the loop goes round through the input path instead, so the tone
-- filter acts on every pass (the loop slowly darkens) and each pass
-- arrives a block late (repeats smear).
local function set_feedback()
  local fb = params:get("feedback")
  local th = params:get("blur") * math.pi / 4
  local self_amt, cross = fb * math.cos(th), fb * math.sin(th)
  local worn = params:get("path") == 2
  -- freeze: keep every sample (pre 1) and write nothing new (rec 0), so the
  -- loops replay unchanged forever: no decay, no growth, whatever the path.
  -- Both levels glide (recpre_slew_time), so freezing doesn't click.
  local frozen = params:get("freeze") == 1
  for i = 1, NUM do
    softcut.rec_level(i, (frozen or clearing) and 0 or 1)
    if clearing then
      softcut.pre_level(i, 0)  -- an erase pass: every cell the head crosses becomes 0
    elseif frozen then
      softcut.pre_level(i, 1)
    else
      softcut.pre_level(i, worn and 0 or self_amt)
    end
    softcut.level_cut_cut(i, i, worn and self_amt or 0)
    -- one direction negative: [[c, s], [-s, c]] is a true rotation, so the
    -- pair's total gain stays fb. With both positive it reaches fb*(c+s),
    -- over 1 at modest blur, and the loops grow without limit.
    softcut.level_cut_cut(i, PARTNER[i], i <= 2 and cross or -cross)
    for j = 1, NUM do
      if j ~= i and j ~= PARTNER[i] then softcut.level_cut_cut(i, j, 0) end
    end
  end
end

local function set_tone()
  local fc = params:get("tone")
  local worn = params:get("path") == 2
  for i = 1, NUM do
    if worn then
      softcut.pre_filter_fc(i, fc)
      softcut.pre_filter_lp(i, 1)
      softcut.pre_filter_dry(i, 0)
      softcut.post_filter_dry(i, 1)
      softcut.post_filter_lp(i, 0)
    else
      softcut.pre_filter_dry(i, 1)
      softcut.pre_filter_lp(i, 0)
      softcut.post_filter_fc(i, fc)
      softcut.post_filter_lp(i, 1)
      softcut.post_filter_dry(i, 0)
    end
  end
end

-- what goes into the loops: the input (adc), the file players, or both
local function set_inputs()
  local recording = params:get("record") == 1
  local src = params:get("source")  -- 1 file, 2 input, 3 both
  local lvl = recording and params:get("rec_level") or 0
  local in_amt = src >= 2 and lvl or 0
  local file_amt = src ~= 2 and lvl or 0
  audio.level_adc_cut(1)
  for i = 1, NUM do
    softcut.level_input_cut(1, i, IN_CH[i] == 1 and in_amt or 0)
    softcut.level_input_cut(2, i, IN_CH[i] == 2 and in_amt or 0)
    softcut.level_cut_cut(SRC_L, i, IN_CH[i] == 1 and file_amt or 0)
    softcut.level_cut_cut(SRC_R, i, IN_CH[i] == 2 and file_amt or 0)
  end
  local play_file = (src ~= 2 and file_len > 0) and 1 or 0
  softcut.play(SRC_L, play_file)
  softcut.play(SRC_R, play_file)
  local mon = params:get("dry_level")
  softcut.level(SRC_L, mon)
  softcut.level(SRC_R, mon)
end

local function load_file(path)
  if path == nil or path == "" or path == "-" or not util.file_exists(path) then return end
  local ch, samples, rate = audio.file_info(path)
  if not samples or samples == 0 then return end
  file_len = math.min(samples / rate, FILE_MAX)
  file_rate = rate / SR
  softcut.buffer_clear_region(FILE_START, FILE_MAX + 1)
  if ch == 1 then
    softcut.buffer_read_mono(path, 0, FILE_START, file_len, 1, 1)
    softcut.buffer_read_mono(path, 0, FILE_START, file_len, 1, 2)
  else
    softcut.buffer_read_stereo(path, 0, FILE_START, file_len)
  end
  for v, b in pairs({[SRC_L] = 1, [SRC_R] = 2}) do
    softcut.buffer(v, b)
    softcut.loop(v, 1)
    softcut.loop_start(v, FILE_START)
    softcut.loop_end(v, FILE_START + file_len)
    softcut.position(v, FILE_START)
    softcut.rate(v, file_rate)
    softcut.fade_time(v, 0.02)
    softcut.rec(v, 0)
  end
  softcut.pan(SRC_L, -1)
  softcut.pan(SRC_R, 1)
  set_inputs()
  note("loaded " .. path:match("[^/]*$"))
end

-- Clearing the buffer alone leaves sound "in flight": audio already read
-- but not yet written back (softcut's one-block voice-to-voice bus, the
-- filters, the crossfade at the loop point), which then recirculates. So
-- clear runs an erase pass: rec 0 and pre 0 for longer than the longest
-- loop takes to go round once, then clears again and restores feedback.
local function clear()
  if clearing then return end
  clearing = true
  set_feedback()
  note("clearing")
  for i = 1, NUM do
    softcut.buffer_clear_region_channel(BUF[i], START[i], 18.9, 0.05)
  end
  clock.run(function()
    local r = math.abs(1 + params:get("tempo") / 100)
    clock.sleep(len[cur_size()][NUM] / r + 0.3)
    for i = 1, NUM do
      softcut.buffer_clear_region_channel(BUF[i], START[i], 18.9, 0)
    end
    clearing = false
    set_feedback()
    note("cleared")
  end)
end

local function setup_softcut()
  softcut.reset()
  audio.level_cut(1)
  for i = 1, NUM do
    softcut.enable(i, 1)
    softcut.buffer(i, BUF[i])
    softcut.level(i, 1)
    softcut.pan(i, BASE_PAN[i])
    softcut.loop(i, 1)
    softcut.fade_time(i, 0.05)
    softcut.position(i, START[i])
    softcut.rec_level(i, 1)
    softcut.rec(i, 1)
    softcut.play(i, 1)
    softcut.level_slew_time(i, 0.1)
    softcut.pan_slew_time(i, 0.2)
    softcut.recpre_slew_time(i, 0.1)
    softcut.rate_slew_time(i, 0.3)
    softcut.post_filter_rq(i, 2)
    softcut.pre_filter_rq(i, 2)
    softcut.phase_quant(i, 1 / 30)
  end
  for _, v in ipairs({SRC_L, SRC_R}) do
    softcut.enable(v, 1)
    softcut.level(v, 0)
    softcut.level_slew_time(v, 0.1)
  end
  softcut.event_phase(function(v, p) if v <= NUM then phase[v] = p end end)
  softcut.poll_start_phase()
end

local function add_params()
  params:add_separator("prime drift")
  params:add_control("feedback", "feedback", controlspec.new(0, 1, "lin", 0.001, 0.66))
  params:set_action("feedback", set_feedback)
  params:add_control("blur", "blur", controlspec.new(0, 1, "lin", 0.001, 0.25))
  params:set_action("blur", set_feedback)
  params:add_control("drift", "drift", controlspec.new(0, 1, "lin", 0.001, 0.5))
  params:add_control("chaos", "chaos", controlspec.new(0, 1, "lin", 0.001, 0.6))
  space:add_param("space", "space", 0.3)
  params:add_option("size", "size", {"S", "M", "L"}, 2)
  params:set_action("size", set_loops)
  params:add_number("tempo", "speed %", -50, 100, 0)
  params:set_action("tempo", set_rates)
  params:add_binary("reverse", "reverse", "toggle", 0)
  params:set_action("reverse", set_rates)
  params:add_binary("record", "record", "toggle", 1)
  params:set_action("record", function(x)
    -- recording again ends a freeze
    if x == 1 and params:get("freeze") == 1 then params:set("freeze", 0) end
    set_inputs()
  end)
  params:add_binary("freeze", "freeze", "toggle", 0)
  params:set_action("freeze", function(x)
    -- freezing turns record off, so unfreezing doesn't pour new sound in
    if x == 1 and params:get("record") == 1 then params:set("record", 0) end
    set_feedback()
    note(x == 1 and "frozen" or "unfrozen")
  end)
  -- auto record: switches record on and off at random times, so the loops
  -- keep catching new bits of the source on their own. Takes are shorter
  -- than the gaps between them. Skipped while frozen or clearing.
  params:add_option("auto_rec", "auto record", {"off", "on"}, 1)
  params:add_control("auto_gap", "auto gap", controlspec.new(2, 60, "exp", 0, 12, "s"))
  params:add_control("tone", "tone", controlspec.new(300, 16000, "exp", 0, 16000, "Hz"))
  params:set_action("tone", set_tone)
  -- trial: crossfade length at each loop's seam. Short seams can leave a
  -- small step that feedback keeps and repeats every pass.
  params:add_option("seam", "seam fade", {"10 ms", "50 ms", "150 ms"}, 2)
  params:set_action("seam", function(x)
    local t = ({0.01, 0.05, 0.15})[x]
    for i = 1, NUM do softcut.fade_time(i, t) end
  end)
  params:add_option("path", "feedback path", {"exact", "worn"}, 1)
  params:set_action("path", function() set_feedback(); set_tone() end)
  params:add_control("wet_level", "wet level", controlspec.new(0, 1, "lin", 0.001, 0.8))
  params:set_action("wet_level", function(x) for i = 1, NUM do softcut.level(i, x) end end)

  params:add_separator("source")
  params:add_option("source", "source", {"file", "input", "both"}, 1)
  params:set_action("source", set_inputs)
  params:add_file("file", "file", DEFAULT_FILE)
  params:set_action("file", load_file)
  -- record level: how loud the source is written into the loops each pass
  -- dry level: the file straight to the output (the input's dry signal is
  -- norns' own monitor level, in the system mix)
  -- wet level (above): the loops to the output; never changes what is recorded
  params:add_control("rec_level", "record level", controlspec.new(0, 1, "lin", 0.001, 0.5))
  params:set_action("rec_level", set_inputs)
  params:add_control("dry_level", "dry level", controlspec.new(0, 1, "lin", 0.001, 0.4))
  params:set_action("dry_level", set_inputs)
  params:add_trigger("clear", "clear loops")
  params:set_action("clear", clear)
end

-- 30 Hz: Lorenz, LFOs, pans
local function tick()
  local dt_tick = 1 / 30
  -- Lorenz (sigma 10, rho 28, beta 8/3), slowed to about one loop every 50 s
  local dt = dt_tick * 0.02
  for _ = 1, 4 do
    local dx = 10 * (ly - lx)
    local dy = lx * (28 - lz) - ly
    local dz = lx * ly - (8 / 3) * lz
    lx, ly, lz = lx + dx * dt / 4, ly + dy * dt / 4, lz + dz * dt / 4
  end
  chaos_a = util.clamp(lx / 20, -1, 1)
  chaos_b = util.clamp((lz - 25) / 15, -1, 1)

  local drift = params:get("drift")
  local chaos = params:get("chaos")
  sway_t = sway_t + dt_tick
  local sway = 0.12 * math.sin(2 * math.pi * sway_t / 89) + 0.07 * math.sin(2 * math.pi * sway_t / 127)

  for i = 1, NUM do
    local c = (i % 2 == 1) and chaos_a or chaos_b
    local hz = LFO_HZ[i] * (0.6 + 0.8 * drift) * (1 + 0.7 * chaos * c)
    lfo_ph[i] = (lfo_ph[i] + hz * dt_tick) % 1
    local u = 0.5 + 0.5 * math.sin(2 * math.pi * lfo_ph[i])
    local b = BASE_PAN[i]
    local side = b < 0 and -1 or 1
    local a = math.abs(b)
    local lo, hi = 0.2 * a, math.min(1, a + 0.6 * (1 - a))
    local moved = lo + (hi - lo) * u
    local p = side * (a + (moved - a) * drift)
    -- sway shifts everything a little, but never across the centre
    p = side * util.clamp(math.abs(p + sway), 0.05, 1)
    softcut.pan(i, p)
  end
end

-- random wait around a mean: 0.4x to 1.6x, so takes never line up
local function wobble(mean) return mean * (0.4 + 1.2 * math.random()) end

local function auto_record()
  while true do
    local on = params:get("record") == 1
    local gap = params:get("auto_gap")
    clock.sleep(on and wobble(gap * 0.3) or wobble(gap))
    if params:get("auto_rec") == 2 and params:get("freeze") == 0 and not clearing then
      params:set("record", on and 0 or 1)
    end
  end
end

-- one full turn of a ring covers a control's whole range. Controls move in
-- raw 0-1 steps (so tone's exp curve feels the same as on E3); speed is a
-- whole-% number, so counts collect until they make a step.
local function arc_delta(n, d)
  local id = (alt and ARC_ALT or ARC_MAIN)[n]
  if not id then return end
  arc_turned[n] = util.time()
  if n <= 3 then turn_row, turn_time = n, util.time() end
  if id == "tempo" then
    arc_acc = arc_acc + d * 150 / ARC_TURN
    local step = arc_acc >= 0 and math.floor(arc_acc) or math.ceil(arc_acc)
    if step ~= 0 then
      arc_acc = arc_acc - step
      params:delta("tempo", step)
    end
  else
    params:set_raw(id, util.clamp(params:get_raw(id) + d / ARC_TURN, 0, 1))
  end
  if n == 4 then
    note((alt and "chaos " or "rec lvl ") .. string.format("%.2f", params:get(id)):gsub("^0", ""))
  end
end

-- push: record on / off, the same as K2. Any ring's push (2011 arcs push
-- per ring) or the single key (2025 arcs) does the same thing.
local function arc_key(n, z)
  if z == 1 then params:set("record", 1 - params:get("record")) end
end

-- LEDs: led 1 is at the top and they count clockwise, like the screen's
-- rings. Each ring: a dim bar for the value, and loop n's head with a tail.
-- While a ring turns, its bar lights up and the head steps back.
local function arc_redraw()
  if not g_arc.device then return end
  local s = cur_size()
  local rec = params:get("record") == 1
  local frozen = params:get("freeze") == 1
  local rev = params:get("reverse") == 1
  local tail = math.floor((40 + 260 * params:get("feedback")) / 360 * 64 + 0.5)
  local now = util.time()
  for n = 1, NUM do
    local lv = {}
    for k = 1, 64 do lv[k] = 0 end
    local turning = now - arc_turned[n] < 1.5
    local bar = turning and 10 or 3
    local id = (alt and ARC_ALT or ARC_MAIN)[n]
    if id == "tempo" then
      -- 0% at the top: faster fills clockwise, slower anticlockwise,
      -- 32 LEDs (half the ring) for 100%
      local t = params:get("tempo")
      local count = math.floor(math.abs(t) * 32 / 100 + 0.5)
      for k = 0, count - 1 do
        local i = t >= 0 and (k % 64) + 1 or ((-1 - k) % 64) + 1
        lv[i] = bar
      end
      lv[1] = math.max(lv[1], bar)
    else
      local count = math.floor(params:get_raw(id) * 64 + 0.5)
      for k = 1, count do lv[k] = bar end
    end
    local t = ((phase[n] - START[n]) / len[s][n]) % 1
    local head = math.floor(t * 64) % 64
    local head_lv = turning and 4 or (rec and 15 or 9)
    if not frozen and not turning then
      -- the tail trails behind the head: anticlockwise of it, or clockwise
      -- when reversed (the head runs the other way)
      for k = 1, tail do
        local i = ((rev and head + k or head - k) % 64) + 1
        local fade = math.floor(9 * (1 - k / (tail + 1)) + 0.5)
        lv[i] = math.max(lv[i], fade)
      end
    end
    lv[head + 1] = math.max(lv[head + 1], head_lv)
    for k = 1, 64 do g_arc:led(n, k, lv[k]) end
  end
  g_arc:refresh()
end

function init()
  for s = 1, 3 do
    len[s], primes[s] = {}, {}
    for i = 1, NUM do
      local n = nearest_prime(math.floor(LEN_S[s][i] * SR))
      primes[s][i] = n
      len[s][i] = n / SR
    end
  end
  setup_softcut()
  space = Space.new({inputs = {"rev_cut_input"}})
  add_params()
  params:bang()
  set_loops()
  -- no file to play (the default is missing): listen to the input instead
  if file_len == 0 and params:get("source") == 1 then params:set("source", 2) end

  g_arc.delta = arc_delta
  g_arc.key = arc_key
  local m = metro.init(function() tick(); arc_redraw() end, 1 / 30)
  m:start()
  local r = metro.init(function() redraw() end, 1 / 15)
  r:start()
  clock.run(auto_record)
end

function enc(n, d)
  turn_row, turn_time = n, util.time()
  if alt then
    if n == 1 then params:delta("space", d)
    elseif n == 2 then params:delta("drift", d)
    elseif n == 3 then params:delta("tone", d) end
  else
    if n == 1 then params:delta("feedback", d)
    elseif n == 2 then params:delta("blur", d)
    elseif n == 3 then params:delta("tempo", d) end
  end
end

function key(n, z)
  if n == 1 then alt = z == 1 return end
  if z == 0 then return end
  if n == 2 then
    if alt then
      params:set("freeze", 1 - params:get("freeze"))
    else
      params:set("record", 1 - params:get("record"))
    end
  elseif n == 3 then
    if alt then clear() else params:set("reverse", 1 - params:get("reverse")) end
  end
end

-- screen: "orbits". The four loops are rings around one centre, shortest
-- inside. Each head trails a tail whose length follows feedback (a longer
-- tail = more of the past kept). Values sit in a right-hand column.
local OX, OY = 31.5, 31.5
local RING_R = {10, 16, 22, 28}
local TRAIL_LV = {3, 7, 12}       -- furthest to nearest segment

local function fmt2(x) return (string.format("%.2f", x):gsub("^0", "")) end

local function arc_seg(r, a1, a2)
  -- move to the arc's start first: an arc joins the current point otherwise
  screen.move(OX + r * math.cos(a1), OY + r * math.sin(a1))
  screen.arc(OX, OY, r, a1, a2)
  screen.stroke()
end

local function draw_rings(rec, frozen)
  local s = cur_size()
  local rev = params:get("reverse") == 1
  local trail = math.rad(40 + 260 * params:get("feedback"))
  screen.aa(0)
  screen.line_width(1)
  for i = 1, NUM do
    local r = RING_R[i]
    screen.level(frozen and 9 or (rec and 2 or 1))
    screen.move(OX + r, OY)
    screen.circle(OX, OY, r)
    screen.stroke()
    -- phase counts down when reversed, so the head already runs anticlockwise
    local t = ((phase[i] - START[i]) / len[s][i]) % 1
    local head = 2 * math.pi * t - math.pi / 2
    if not frozen then
      local seg = trail / 3
      for k = 1, 3 do
        -- k = 1 is the furthest segment from the head
        screen.level(TRAIL_LV[k])
        if rev then
          local a2 = head + (4 - k) * seg
          arc_seg(r, a2 - seg, a2)
        else
          local a1 = head - (4 - k) * seg
          arc_seg(r, a1, a1 + seg)
        end
      end
    end
    screen.aa(1)
    screen.level(15)
    local hx, hy = OX + r * math.cos(head), OY + r * math.sin(head)
    screen.move(hx + 1.5, hy)
    screen.circle(hx, hy, 1.5)
    screen.fill()
    screen.aa(0)
  end
end

local function rows()
  if alt then
    local tone = params:get("tone")
    return {
      {"space", fmt2(params:get("space"))},
      {"drift", fmt2(params:get("drift"))},
      {"tone", tone >= 1000 and string.format("%.1fk", tone / 1000)
        or string.format("%d", math.floor(tone + 0.5))},
    }
  end
  local t = params:get("tempo")
  return {
    {"fb", fmt2(params:get("feedback"))},
    {"blur", fmt2(params:get("blur"))},
    {"speed", (t > 0 and "+" or "") .. t .. "%"},
  }
end

local function status(rec, frozen)
  if util.time() - msg_time < 2 then return msg end
  local word = clearing and "clear" or frozen and "frz" or rec and "rec"
    or (params:get("auto_rec") == 2 and "auto") or nil
  local rev = params:get("reverse") == 1
  if word and rev then return word .. " rev" end
  return word or (rev and "rev" or "")
end

function redraw()
  screen.clear()
  local rec = params:get("record") == 1
  local frozen = params:get("freeze") == 1
  draw_rings(rec, frozen)
  screen.aa(0)
  local turning = util.time() - turn_time < 1.5
  for n, row in ipairs(rows()) do
    local y = 16 + 12 * n
    local hot = not turning or n == turn_row
    screen.level(hot and 4 or 2)
    screen.move(70, y)
    screen.text(row[1])
    screen.level(hot and 15 or 4)
    screen.move(127, y)
    screen.text_right(row[2])
  end
  screen.level(15)
  screen.move(127, 7)
  screen.text_right(status(rec, frozen))
  screen.update()
end

function cleanup()
  softcut.poll_stop_phase()
  if space then space:restore() end
end
