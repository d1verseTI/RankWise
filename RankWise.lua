-- RankWise: which rank of each mana spell is the wise pick.
--
-- For every damage or healing spell with a mana cost, all the ranks you know
-- are compared with your current spell power, healing bonus and crit:
--   amount per cast, time per cast, amount per second, mana, amount per mana.
-- Each spell gets these picks:
--   Max          the top rank: the most per cast (and usually per second)
--   Efficient    the rank with the most damage/healing per mana
--   Balanced     the most efficient rank that still does at least
--                db.comparable (75%) of the top rank's amount
--   Obsolete     a rank that another rank beats on amount AND total mana
--                (bigger for the same or less mana), e.g. after the penalty
--                for spells learned before level 20
-- Other ranks are smaller steps: for heals, the cheapest rank that covers
-- what the target is missing is the mana-wise choice (no overhealing).
--
-- Numbers come from the spell tooltips plus classic rules for spell power
-- coefficients and the low-rank penalty. Talents the tooltip doesn't show,
-- hit chance, resistances and overhealing are ignored: a guide, not a sim.
--
--   (here)       engine, /rw window, slash commands
--   Tooltip.lua  rank advice in spell tooltips

local ADDON, RW = ...

local DEFAULTS = {
  point = "CENTER", x = 0, y = 0,
  tips = true, comparable = 0.75, view = "auto",
  tbcPenalty = false,   -- the TBC rule for lower ranks (see RankPenalty)
}

local GCD = 1.5
local SPELL_CRIT_MULT = 1.5   -- spell crits (and classic heal crits) do 150%

local SCHOOLS = { Holy = 2, Fire = 3, Nature = 4, Frost = 5, Shadow = 6, Arcane = 7 }

local db

local function Secret(v) return issecretvalue and issecretvalue(v) end
local function Safe(v) if Secret(v) then return nil end return v end
local function SafeCall(fn, ...)
  if not fn then return nil end
  local ok, a, b, c, d = pcall(fn, ...)
  if not ok then return nil end
  return Safe(a), Safe(b), Safe(c), Safe(d)
end
RW.Secret, RW.Safe, RW.SafeCall = Secret, Safe, SafeCall

---------------------------------------------------------------------------
-- API compatibility (Forever has a mix of classic and modern APIs)
---------------------------------------------------------------------------

local function SpellInfo(id)
  if C_Spell and C_Spell.GetSpellInfo then
    local ok, info = pcall(C_Spell.GetSpellInfo, id)
    if ok and info then return Safe(info.name), Safe(info.iconID), Safe(info.castTime) end
  elseif GetSpellInfo then
    local name, _, icon, cast = SafeCall(GetSpellInfo, id)
    return name, icon, cast
  end
end
RW.SpellInfo = SpellInfo

local function SpellRank(id)
  return SafeCall((C_Spell and C_Spell.GetSpellSubtext) or GetSpellSubtext, id) or ""
end

local function SpellDescription(id)
  return SafeCall((C_Spell and C_Spell.GetSpellDescription) or GetSpellDescription, id) or ""
end

local function RequestSpellData(id)
  if C_Spell and C_Spell.RequestLoadSpellData then pcall(C_Spell.RequestLoadSpellData, id) end
end

-- Mana cost, or 0 when the spell costs something else (or nothing).
local function ManaCost(id)
  local fn = (C_Spell and C_Spell.GetSpellPowerCost) or GetSpellPowerCost
  local costs = SafeCall(fn, id)
  if type(costs) ~= "table" then return 0 end
  for _, c in ipairs(costs) do
    local cost, name, ptype = Safe(c.cost), Safe(c.name), Safe(c.type)
    if cost and cost > 0 and (name == "MANA" or (name == nil and ptype == 0)) then return cost end
  end
  return 0
end

local function SpellCooldown(id)
  local ms = SafeCall(GetSpellBaseCooldown, id)
  return ms and ms / 1000 or 0
end

local function LevelLearned(id)
  return SafeCall(GetSpellLevelLearned or (C_Spell and C_Spell.GetSpellLevelLearned), id)
end

-- All active (non-passive) spells in your spellbook, every rank.
local function SpellbookSpellIDs()
  local ids, seen = {}, {}
  local function add(id)
    if id and not Secret(id) and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
  end
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
    local bank = Enum.SpellBookSpellBank.Player
    for tab = 1, C_SpellBook.GetNumSpellBookSkillLines() do
      local line = C_SpellBook.GetSpellBookSkillLineInfo(tab)
      if line and not line.shouldHide then
        for i = line.itemIndexOffset + 1, line.itemIndexOffset + line.numSpellBookItems do
          local info = C_SpellBook.GetSpellBookItemInfo(i, bank)
          if info and info.itemType == Enum.SpellBookItemType.Spell and not info.isPassive and not info.isOffSpec then
            add(info.spellID)
          end
        end
      end
    end
  elseif GetNumSpellTabs then
    for tab = 1, GetNumSpellTabs() do
      local _, _, offset, num = GetSpellTabInfo(tab)
      for i = offset + 1, offset + num do
        local kind, id = GetSpellBookItemInfo(i, BOOKTYPE_SPELL)
        if kind == "SPELL" and not (IsPassiveSpell and IsPassiveSpell(i, BOOKTYPE_SPELL)) then add(id) end
      end
    end
  end
  return ids
end

-- Tooltip lines (for "Channeled").
local scanner
local function TooltipLines(id)
  local lines = {}
  if C_TooltipInfo and C_TooltipInfo.GetSpellByID then
    local ok, data = pcall(C_TooltipInfo.GetSpellByID, id)
    if ok and data and data.lines then
      for _, l in ipairs(data.lines) do
        local a, b = Safe(l.leftText), Safe(l.rightText)
        if a then lines[#lines + 1] = a end
        if b then lines[#lines + 1] = b end
      end
    end
    return lines
  end
  if not scanner then
    scanner = CreateFrame("GameTooltip", "RankWiseScanTip", nil, "GameTooltipTemplate")
  end
  scanner:SetOwner(WorldFrame, "ANCHOR_NONE")
  scanner:ClearLines()
  pcall(scanner.SetSpellByID, scanner, id)
  for i = 1, scanner:NumLines() do
    for _, side in ipairs({ "Left", "Right" }) do
      local fs = _G["RankWiseScanTipText" .. side .. i]
      local t = fs and Safe(fs:GetText())
      if t then lines[#lines + 1] = t end
    end
  end
  scanner:Hide()
  return lines
end

local function HasLine(lines, pattern)
  for _, l in ipairs(lines) do if l:find(pattern) then return true end end
  return false
end

---------------------------------------------------------------------------
-- Parsing spell descriptions (enUS)
---------------------------------------------------------------------------

-- Collapse runs of spaces/newlines: Forever's texts can have double spaces
-- ("18 to 20  Frost damage"), which would break the patterns below.
local function Normalize(desc)
  return (desc:gsub("%s+", " "))
end

-- Damage spell: direct and/or over-time damage of a magic school.
local function ParseDamage(desc)
  if desc:find("weapon") or desc:find("[Rr]anged") or desc:find("attack power") then return nil end
  -- Not castable damage: shields/wards ("absorbs 165 Frost damage"), damage
  -- to attackers (Thorns, Lightning Shield), totems/pets (Searing Totem).
  if desc:find("[Aa]bsorb") or desc:find("attacker") or desc:find("[Ss]ummons") or desc:find("struck") then return nil end
  local p = { kind = "damage" }
  p.aoe = desc:find("enemies") ~= nil or desc:find(" area") ~= nil or desc:find("all enemy") ~= nil
  p.slows = desc:find("[Ss]low") ~= nil or desc:find("movement speed") ~= nil

  -- Per-second channels: "26 Arcane damage each second for 5 sec"
  local n, s, d = desc:match("(%d+) (%a+) damage each second for (%d+) sec")
  if not n then n, s, d = desc:match("(%d+) (%a+) damage every second for (%d+) sec") end
  if n and SCHOOLS[s] then
    p.dot, p.dur, p.school = tonumber(n) * tonumber(d), tonumber(d), s
    return p
  end

  local text = desc
  local dn, ds, dd = text:match("(%d+) (%a+) damage over (%d+) sec")
  if dn and SCHOOLS[ds] then
    p.dot, p.dur, p.school = tonumber(dn), tonumber(dd), ds
    text = text:gsub("%d+ %a+ damage over %d+ sec", "", 1)
  end

  local lo, hi, s2 = text:match("(%d+) to (%d+) (%a+) damage")
  if lo and SCHOOLS[s2] then
    p.direct = (tonumber(lo) + tonumber(hi)) / 2
    p.school = p.school or s2
  else
    local one, s3 = text:match("(%d+) (%a+) damage")
    if one and SCHOOLS[s3] then
      p.direct = tonumber(one)
      p.school = p.school or s3
    end
  end

  if not (p.direct or p.dot) then return nil end
  return p
end
RW.ParseDamage = ParseDamage

-- Healing spell, from classic tooltip wordings:
--   "Heal your target for 47 to 58."                        (Lesser Heal)
--   "Heals the target of 45 damage over 15 sec."            (Renew)
--   "Heals the target for 32 over 12 sec."                  (Rejuvenation)
--   "Heals a friendly target for 93 to 107 and another 98 over 21 sec." (Regrowth)
--   "... heals party members within 30 yards for 312 to 333." (Prayer of Healing)
--   "Heals all nearby group members for 98 every 2 seconds for 10 sec." (Tranquility)
local function ParseHeal(desc)
  if not desc:find("[Hh]eal") then return nil end
  -- Not a castable heal: shields, totems, heals triggered by something else.
  if desc:find("[Aa]bsorb") or desc:find("[Ss]ummons") or desc:find("[Tt]otem") or desc:find("struck")
    or desc:find("[Ww]hen you") or desc:find("chance") then return nil end
  local p = { kind = "heal" }
  p.aoe = desc:find("party members") ~= nil or desc:find("group members") ~= nil or desc:find("raid members") ~= nil

  -- Periodic channels: "for 98 every 2 seconds for 10 sec"
  local n, every, d = desc:match("(%d+) every (%d+) sec%a* for (%d+) sec")
  if n then
    p.dot, p.dur = tonumber(n) * math.floor(tonumber(d) / tonumber(every)), tonumber(d)
    return p
  end

  local text = desc
  for _, pat in ipairs({
    "another (%d+) over (%d+) sec", "of (%d+) damage over (%d+) sec",
    "for (%d+) over (%d+) sec", "(%d+) health over (%d+) sec", "(%d+) damage over (%d+) sec",
  }) do
    local a, b = text:match(pat)
    if a then
      p.dot, p.dur = tonumber(a), tonumber(b)
      text = text:gsub(pat:gsub("%(%%d%+%)", "%%d+"), "", 1)
      break
    end
  end

  local lo, hi = text:match("for (%d+) to (%d+)")
  if not lo then lo, hi = text:match("(%d+) to (%d+) heal") end
  if not lo then lo, hi = text:match("(%d+) to (%d+) health") end
  if lo then
    p.direct = (tonumber(lo) + tonumber(hi)) / 2
  else
    local one = text:match("for (%d+)%f[^%d]")
    if one then p.direct = tonumber(one) end
  end

  if not (p.direct or p.dot) then return nil end
  return p
end
RW.ParseHeal = ParseHeal

---------------------------------------------------------------------------
-- Calculations
---------------------------------------------------------------------------

-- Classic spell power coefficients (same for damage and healing):
--   direct: cast time / 3.5 (instants count as 1.5 s), max 1
--   over time: duration / 15, max 1
--   both:   the two are split by their share (classic hybrid formula)
--   channel: duration / 3.5, max 1
--   AoE: about 1/3; damage spells with a slow: -5%
local function Coefficients(p, cast, channel)
  local cDirect, cDot = 0, 0
  if channel then
    cDot = math.min((p.dur or 0) / 3.5, 1)
  elseif p.direct and p.dot then
    local d = math.min(math.max(cast, GCD), 3.5) / 3.5
    local o = math.min((p.dur or 0) / 15, 1)
    local dotShare = o / (o + d)
    cDirect, cDot = d * (1 - dotShare), o * dotShare
  elseif p.direct then
    cDirect = math.min(math.max(cast, GCD), 3.5) / 3.5
  elseif p.dot then
    cDot = math.min((p.dur or 0) / 15, 1)
  end
  if p.aoe then cDirect, cDot = cDirect / 3, cDot / 3 end
  if p.slows then cDirect, cDot = cDirect * 0.95, cDot * 0.95 end
  return cDirect, cDot
end

-- Spell power / healing bonus penalty:
--   classic (always): spells learned before level 20 lose 3.75% of the bonus
--     per level below 20. This is the only penalty in vanilla, which is why
--     lower ranks are so mana-efficient there.
--   TBC rule (/rw tbc): a rank also loses bonus once you're more than 5 levels
--     past the next rank's level. With it, top ranks win almost everywhere.
local function RankPenalty(learned, nextLearned, playerLevel, tbc)
  local f = 1
  if learned and learned < 20 then f = f * (1 - (20 - learned) * 0.0375) end
  if tbc and nextLearned and playerLevel and playerLevel > 0 then
    f = f * math.min(1, (nextLearned - 1 + 5) / playerLevel)
  end
  return math.max(f, 0)
end
RW.RankPenalty = RankPenalty

local function HealCrit()
  local holy = SafeCall(GetSpellCritChance, 2) or 0
  local nature = SafeCall(GetSpellCritChance, 4) or 0
  return math.max(holy, nature) / 100
end

local function RankRow(s, level)
  local p = s.parse
  local bonus, crit
  if p.kind == "heal" then
    bonus, crit = SafeCall(GetSpellBonusHealing) or 0, HealCrit()
  else
    local school = SCHOOLS[p.school]
    bonus = SafeCall(GetSpellBonusDamage, school) or 0
    crit = (SafeCall(GetSpellCritChance, school) or 0) / 100
  end
  local cast = (s.castMs or 0) / 1000
  local cDirect, cDot = Coefficients(p, cast, s.channel)
  local pen = RankPenalty(s.learned, s.nextLearned, level, db.tbcPenalty)

  local direct = p.direct and (p.direct + cDirect * pen * bonus) * (1 + crit * (SPELL_CRIT_MULT - 1)) or 0
  local over = p.dot and (p.dot + cDot * pen * bonus) or 0
  local amount = direct + over
  local time = s.channel and (p.dur or GCD) or math.max(cast, GCD)
  local overTime = p.dot and not p.direct and not s.channel

  local notes = {}
  if s.channel then notes[#notes + 1] = "channel" end
  if overTime then notes[#notes + 1] = p.kind == "heal" and "HoT" or "DoT" end
  if p.aoe then notes[#notes + 1] = p.kind == "heal" and "group, per target" or "AoE, per target" end
  if s.cooldown > time then notes[#notes + 1] = ("CD %ds"):format(s.cooldown) end
  if pen < 0.999 then notes[#notes + 1] = ("bonus x%.2f"):format(pen) end

  return {
    id = s.id, name = s.name, rank = s.rank, rankNum = tonumber(s.rank:match("(%d+)")), icon = s.icon,
    kind = p.kind, amount = amount, time = time, perSec = amount / time,
    cost = s.cost, perMana = amount / s.cost,
    aoe = p.aoe, overTime = overTime, dur = p.dur, cooldown = s.cooldown,
    learned = s.learned, pen = pen, bonus = bonus,
    note = table.concat(notes, ", "),
  }
end

-- Picks for one spell's ranks (sorted low to high).
local function Judge(g)
  local ranks = g.ranks
  g.top = ranks[#ranks]
  for _, r in ipairs(ranks) do
    r.group = g
    if not g.eff or r.perMana > g.eff.perMana then g.eff = r end
  end
  local floor = g.top.amount * db.comparable
  for _, r in ipairs(ranks) do
    if r.amount >= floor and (not g.balanced or r.perMana > g.balanced.perMana) then g.balanced = r end
  end
  if g.balanced == g.top or g.balanced == g.eff then g.balanced = nil end
  -- Obsolete: another rank does at least as much for no more mana, and is
  -- clearly better on one of the two (1% margin against rounding). A rank
  -- that's smaller but cheaper still has a use (a small heal, a finishing hit).
  for _, r in ipairs(ranks) do
    for _, o in ipairs(ranks) do
      if o ~= r and o.amount >= r.amount and o.cost <= r.cost
        and (o.amount > r.amount * 1.01 or o.cost < r.cost) then
        if not r.obsolete or o.amount > r.obsolete.amount then r.obsolete = o end
      end
    end
  end
  -- The next smaller rank that isn't obsolete (for "covers X to Y").
  local prev
  for _, r in ipairs(ranks) do
    if not r.obsolete then r.below = prev; prev = r end
  end
  for _, r in ipairs(ranks) do
    if #ranks == 1 then r.role = "only"
    elseif r == g.eff and r == g.top then r.role = "both"
    elseif r == g.top then r.role = "max"
    elseif r == g.eff then r.role = "eff"
    elseif r == g.balanced then r.role = "balanced"
    elseif r.obsolete then r.role = "obsolete"
    else r.role = "smaller"
    end
  end
end

-- Every damage / healing spell with a mana cost, grouped by name (ranks).
local pendingData = false
local skipped = {}   -- spells we looked at but couldn't read (shown + saved)
local function Collect()
  local byName = {}
  wipe(skipped)
  db.scan = {}       -- every mana spell scanned, saved for troubleshooting
  for _, id in ipairs(SpellbookSpellIDs()) do
    local name, icon, castMs = SpellInfo(id)
    local cost = ManaCost(id)
    if name and cost > 0 then
      local desc = Normalize(SpellDescription(id))
      db.scan[#db.scan + 1] = ("%d | %s | %s | %d | %s"):format(id, name, SpellRank(id), cost, desc)
      if desc == "" then
        RequestSpellData(id); pendingData = true
        skipped[name] = "text not loaded"
      else
        local parse = ParseDamage(desc) or ParseHeal(desc)
        if parse then
          local s = {
            id = id, name = name, icon = icon, castMs = castMs or 0, cost = cost, parse = parse,
            rank = SpellRank(id), cooldown = SpellCooldown(id), learned = LevelLearned(id),
          }
          s.channel = HasLine(TooltipLines(id), "^Channeled")
          byName[name] = byName[name] or {}
          table.insert(byName[name], s)
        elseif (desc:find("damage") or desc:find("[Hh]eal")) and not desc:find("[Aa]bsorb")
          and not desc:find("[Ss]ummons") and not desc:find("[Tt]otem") then
          skipped[name] = "couldn't read the amount"
        end
      end
    end
  end
  for name in pairs(byName) do skipped[name] = nil end
  return byName
end

---------------------------------------------------------------------------
-- Engine: one shared result that the window and tooltips read (RW.state).
---------------------------------------------------------------------------

RW.state = nil
RW.listeners = {}
function RW.OnUpdate(fn) table.insert(RW.listeners, fn) end

local function Compute()
  pendingData = false
  local level = UnitLevel("player")
  local st = { damage = {}, heal = {}, byID = {}, byName = {} }
  for name, list in pairs(Collect()) do
    table.sort(list, function(a, b)
      if (a.learned or 0) ~= (b.learned or 0) then return (a.learned or 0) < (b.learned or 0) end
      return a.cost < b.cost
    end)
    local g = { name = name, ranks = {} }
    for i, s in ipairs(list) do
      local nxt = list[i + 1]
      s.nextLearned = nxt and nxt.learned or nil
      local r = RankRow(s, level)
      g.ranks[#g.ranks + 1] = r
      st.byID[r.id] = r
    end
    g.kind, g.icon = g.ranks[1].kind, g.ranks[#g.ranks].icon
    Judge(g)
    st.byName[name] = g
    table.insert(st[g.kind], g)
  end
  -- Overall picks per kind: single target, no cooldown, top or best rank.
  for _, kind in ipairs({ "damage", "heal" }) do
    table.sort(st[kind], function(a, b) return a.name < b.name end)
    local sum = {}
    for _, g in ipairs(st[kind]) do
      for _, r in ipairs(g.ranks) do
        if not r.aoe and r.cooldown <= r.time then
          if not sum.perMana or r.perMana > sum.perMana.perMana then sum.perMana = r end
          if not sum.perSec or r.perSec > sum.perSec.perSec then sum.perSec = r end
        end
      end
    end
    st[kind .. "Sum"] = sum
  end
  st.skipped = {}
  for name in pairs(skipped) do st.skipped[#st.skipped + 1] = name end
  table.sort(st.skipped)
  return st
end
RW.Compute = Compute

local pendingRetries = 0
function RW.Update()
  local ok, st = pcall(Compute)
  if not ok then db.lastError = tostring(st); return end
  -- In combat the client can hide spell texts: keep the last good result.
  if next(st.byID) == nil and RW.state and next(RW.state.byID) and InCombatLockdown() then return end
  RW.state = st
  for _, fn in ipairs(RW.listeners) do pcall(fn, st) end
  if pendingData and pendingRetries < 5 then
    pendingRetries = pendingRetries + 1
    C_Timer.After(1, RW.Update)
  else
    pendingRetries = 0
  end
end

local function RankLabel(r)
  if r.rank and r.rank ~= "" then return r.rank end
  return r.rankNum and ("Rank " .. r.rankNum) or "Rank ?"
end
RW.RankLabel = RankLabel

---------------------------------------------------------------------------
-- Window (/rw): spells with their ranks, damage or healing
---------------------------------------------------------------------------

local ROW_H, MAX_ROWS = 18, 28
local frame = CreateFrame("Frame", "RankWiseFrame", UIParent)
frame:SetSize(720, 200)
frame:SetFrameStrata("DIALOG")
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:EnableMouseWheel(true)
frame:RegisterForDrag("LeftButton")
frame:Hide()
tinsert(UISpecialFrames, "RankWiseFrame")   -- Escape closes it

local bg = frame:CreateTexture(nil, "BACKGROUND")
bg:SetAllPoints()
bg:SetColorTexture(0.05, 0.05, 0.07, 0.92)
local edge = frame:CreateTexture(nil, "BACKGROUND", nil, -1)
edge:SetPoint("TOPLEFT", -1, 1); edge:SetPoint("BOTTOMRIGHT", 1, -1)
edge:SetColorTexture(0.3, 0.3, 0.35, 1)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", 12, -10)
title:SetText("RankWise")

local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 2, 2)

local RenderWindow
local tabs = {}
local function Tab(key, label, x)
  local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  b:SetSize(90, 20)
  b:SetPoint("TOPLEFT", x, -10)
  b:SetText(label)
  b:SetScript("OnClick", function() db.view = key; frame.offset = 0; RenderWindow(RW.state) end)
  tabs[key] = b
end
Tab("damage", "Damage", 120)
Tab("heal", "Healing", 214)

local summary = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
summary:SetPoint("TOPLEFT", 12, -38)
summary:SetPoint("RIGHT", -12, 0)
summary:SetJustifyH("LEFT")
summary:SetSpacing(3)

local footer = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
footer:SetPoint("BOTTOMLEFT", 12, 8)
footer:SetPoint("RIGHT", -12, 0)
footer:SetJustifyH("LEFT")

frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", function(self)
  self:StopMovingOrSizing()
  local point, _, _, x, y = self:GetPoint()
  db.point, db.x, db.y = point, x, y
end)
frame.offset = 0
frame:SetScript("OnMouseWheel", function(self, delta)
  self.offset = math.max(0, (self.offset or 0) - delta * 3)
  RenderWindow(RW.state)
end)

local header, rows = {}, {}
local function Cell(isHeader)
  return frame:CreateFontString(nil, "OVERLAY", isHeader and "GameFontNormalSmall" or "GameFontHighlightSmall")
end

local function Layout(cols, top)
  for c = 1, math.max(#cols, #header) do
    header[c] = header[c] or Cell(true)
    header[c]:SetShown(cols[c] ~= nil)
  end
  local x = 12
  for c, col in ipairs(cols) do
    local h = header[c]
    h:ClearAllPoints()
    h:SetPoint("TOPLEFT", x, -top)
    h:SetWidth(col.w)
    h:SetJustifyH(col.right and "RIGHT" or "LEFT")
    h:SetText(col.title)
    col.x = x
    x = x + col.w + 8
  end
  frame:SetWidth(math.max(720, x + 4))
end

local function Row(i)
  local r = rows[i]
  if r then return r end
  r = { cells = {} }
  r.icon = frame:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(ROW_H - 2, ROW_H - 2)
  r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  r.hl = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
  r.hl:SetHeight(ROW_H)
  -- click target for spell rows (expand / collapse their ranks)
  r.btn = CreateFrame("Button", nil, frame)
  r.btn:SetHeight(ROW_H)
  r.btn:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  r.btn:SetScript("OnClick", function(self) if self.item and self.item.onClick then self.item.onClick() end end)
  rows[i] = r
  return r
end

local function Fmt(v, f) if not v then return "-" end return (f or "%.0f"):format(v) end

local GOLD, BLUE, GREEN, GREY, WHITE = { 1, 0.82, 0 }, { 0.4, 0.8, 1 }, { 0.5, 1, 0.5 }, { 0.55, 0.55, 0.55 }, { 1, 1, 1 }

local function Render(list, cols, values, top, colorFor)
  Layout(cols, top)
  local y = top + ROW_H
  local maxOffset = math.max(0, #list - MAX_ROWS)
  frame.offset = math.min(frame.offset or 0, maxOffset)
  local first = frame.offset
  local shown = math.min(#list - first, MAX_ROWS)
  for i = 1, math.max(shown, #rows) do
    local r = Row(i)
    local item = list[first + i]
    local visible = i <= shown
    r.icon:SetShown(visible and not item.noIcon); r.hl:SetShown(visible)
    r.btn:SetShown(visible and item.onClick ~= nil)
    r.btn.item = visible and item or nil
    for c = 1, math.max(#cols, #r.cells) do
      r.cells[c] = r.cells[c] or Cell(false)
      r.cells[c]:SetShown(visible and cols[c] ~= nil)
    end
    if visible then
      local rowTop = -(y + (i - 1) * ROW_H)
      r.hl:ClearAllPoints()
      r.hl:SetPoint("TOPLEFT", 8, rowTop + 1); r.hl:SetPoint("RIGHT", -8, 0)
      r.btn:ClearAllPoints()
      r.btn:SetPoint("TOPLEFT", 8, rowTop + 1); r.btn:SetPoint("RIGHT", -8, 0)
      r.hl:SetColorTexture(1, 1, 1, item.group and 0.06 or 0)
      r.icon:ClearAllPoints()
      r.icon:SetPoint("TOPLEFT", cols[1].x, rowTop)
      r.icon:SetTexture(item.icon or 134400)
      local color = colorFor(item) or WHITE
      local vals = values(item)
      for c, col in ipairs(cols) do
        local fs = r.cells[c]
        fs:ClearAllPoints()
        local xOff = col.x + (c == 1 and ROW_H + 2 or 0)
        fs:SetPoint("TOPLEFT", xOff, rowTop - 2)
        fs:SetWidth(col.w - (c == 1 and ROW_H + 2 or 0))
        fs:SetJustifyH(col.right and "RIGHT" or "LEFT")
        fs:SetWordWrap(false)
        fs:SetText(vals[c])
        fs:SetTextColor(color[1], color[2], color[3])
      end
    end
  end
  local more = #list - first - shown
  return y + shown * ROW_H, first, more
end

-- Short pick label, shared with the tooltips.
local ROLE_TEXT = {
  only = "only rank", both = "max + most efficient", max = "max",
  eff = "most efficient", balanced = "balanced", obsolete = "obsolete",
  smaller = "smaller, cheaper",
}
RW.ROLE_TEXT = ROLE_TEXT
local ROLE_COLOR = { both = GOLD, max = GOLD, eff = BLUE, balanced = GREEN, obsolete = GREY }

local function CurrentView(st)
  local view = db.view
  if view ~= "damage" and view ~= "heal" then
    view = (#st.heal > #st.damage) and "heal" or "damage"
  end
  return view
end

local function SummaryLines(st, view)
  local word = view == "heal" and "healing" or "damage"
  local lines = {}
  local sum = st[view .. "Sum"]
  if sum.perMana then
    local r = sum.perMana
    lines[#lines + 1] = ("|cff66ccffMost %s per mana:|r %s (%s) - %.2f per mana, %.0f per sec"):format(word, r.name, RankLabel(r), r.perMana, r.perSec)
  end
  if sum.perSec then
    local r = sum.perSec
    lines[#lines + 1] = ("|cffffd100Most %s per second:|r %s (%s) - %.0f per sec, %.2f per mana"):format(word, r.name, RankLabel(r), r.perSec, r.perMana)
  end
  local obsolete = 0
  for _, g in ipairs(st[view]) do
    for _, r in ipairs(g.ranks) do if r.role == "obsolete" then obsolete = obsolete + 1 end end
  end
  if obsolete > 0 then
    lines[#lines + 1] = ("|cff999999%d obsolete rank%s: another rank of the same spell does more for the same or less mana.|r"):format(obsolete, obsolete == 1 and "" or "s")
  end
  if #lines == 0 then
    lines[1] = ("No %s spells with a mana cost found in your spellbook."):format(word)
  end
  return lines
end

function RenderWindow(st)
  if not st or not frame:IsShown() then return end
  local view = CurrentView(st)
  for key, b in pairs(tabs) do
    local n = #st[key]
    b:SetText((key == "heal" and "Healing" or "Damage") .. (n > 0 and (" (%d)"):format(n) or ""))
    if key == view then b:LockHighlight() else b:UnlockHighlight() end
  end
  summary:SetText(table.concat(SummaryLines(st, view), "\n"))

  RW.open = RW.open or {}
  local list = {}
  for _, g in ipairs(st[view]) do
    local name = g.name
    local item = { group = g, icon = g.icon }
    if #g.ranks > 1 then
      item.onClick = function() RW.open[name] = not RW.open[name]; RenderWindow(RW.state) end
    end
    list[#list + 1] = item
    if RW.open[name] and #g.ranks > 1 then
      for i = #g.ranks, 1, -1 do list[#list + 1] = { rank = g.ranks[i], noIcon = true } end
    end
  end

  local word = view == "heal" and "Heal" or "Dmg"
  local cols = {
    { title = "Spell", w = 190 }, { title = "Avg " .. word:lower(), w = 60, right = true },
    { title = "Time", w = 40, right = true }, { title = word .. "/sec", w = 60, right = true },
    { title = "Mana", w = 45, right = true }, { title = word .. "/mana", w = 65, right = true },
    { title = "Pick", w = 190 },
  }
  local top = 38 + summary:GetStringHeight() + 12
  local bottom, first, more = Render(list, cols, function(item)
    if item.group then
      local g = item.group
      local marker = #g.ranks > 1 and (RW.open[g.name] and "|cffffd100[-]|r " or "|cffffd100[+]|r ") or ""
      local t = g.top
      local pick
      if #g.ranks == 1 then pick = "only rank"
      elseif g.eff == g.top then pick = "top rank is also the most efficient"
      else
        pick = ("efficient: %s (%.2f/mana, +%d%%)"):format(RankLabel(g.eff), g.eff.perMana, (g.eff.perMana / t.perMana - 1) * 100 + 0.5)
      end
      return { marker .. g.name .. (#g.ranks > 1 and (" |cff999999(%d)|r"):format(#g.ranks) or ""),
        Fmt(t.amount), Fmt(t.time, "%.1fs"), Fmt(t.perSec), Fmt(t.cost), Fmt(t.perMana, "%.2f"), pick }
    end
    local r = item.rank
    local pick = ROLE_TEXT[r.role] or ""
    if r.role == "obsolete" then pick = ("obsolete - use %s"):format(RankLabel(r.obsolete)) end
    if r.note ~= "" then pick = pick .. (pick ~= "" and " |cff999999- " or "|cff999999") .. r.note .. "|r" end
    return { "      " .. RankLabel(r), Fmt(r.amount), Fmt(r.time, "%.1fs"), Fmt(r.perSec), Fmt(r.cost), Fmt(r.perMana, "%.2f"), pick }
  end, top, function(item)
    if item.rank then return ROLE_COLOR[item.rank.role] or { 0.85, 0.85, 0.85 } end
  end)

  local foot = {}
  if #st.skipped > 0 then foot[#foot + 1] = "|cffff8040Couldn't read:|r " .. table.concat(st.skipped, ", ") end
  local nav = "Click a spell to see its ranks."
  if first > 0 or more > 0 then nav = nav .. (" Scroll for more (%d above, %d below)."):format(first, more) end
  foot[#foot + 1] = nav .. " Guide only: ignores talents, resists and overhealing."
    .. (db.tbcPenalty and " TBC rank penalty on." or "")
  footer:SetText(table.concat(foot, "\n"))
  frame:SetHeight(bottom + 22 + footer:GetStringHeight())
end
RW.OnUpdate(RenderWindow)

frame:SetScript("OnShow", function()
  if RW.state then RenderWindow(RW.state) end
  RW.Update()
end)

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local queued
function RW.QueueUpdate()
  if queued or not db then return end
  queued = true
  C_Timer.After(0.5, function() queued = false; RW.Update() end)
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
for _, e in ipairs({ "SPELLS_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_UP",
  "CHARACTER_POINTS_CHANGED", "PLAYER_REGEN_ENABLED" }) do
  events:RegisterEvent(e)
end
events:RegisterUnitEvent("UNIT_AURA", "player")   -- spell power buffs
events:SetScript("OnEvent", function(self, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    RankWiseDB = RankWiseDB or {}
    db = RankWiseDB
    RW.db = db
    for k, v in pairs(DEFAULTS) do if db[k] == nil then db[k] = v end end
    frame:ClearAllPoints()
    frame:SetPoint(db.point, UIParent, db.point, db.x, db.y)
    self:UnregisterEvent("ADDON_LOADED")
    return
  end
  if event == "PLAYER_LOGIN" then C_Timer.After(2, RW.Update); return end
  -- Out of combat only: in combat the texts can be hidden and nothing changes.
  if db and not InCombatLockdown() then RW.QueueUpdate() end
end)

local function Print(msg) print("|cff33ff99RankWise|r: " .. msg) end
RW.Print = Print

SLASH_RANKWISE1 = "/rw"
SLASH_RANKWISE2 = "/rankwise"
SlashCmdList.RANKWISE = function(msg)
  local cmd, arg = (msg or ""):lower():match("^(%S*)%s*(.-)$")
  if cmd == "tips" then
    db.tips = not db.tips
    Print("tooltip advice " .. (db.tips and "on" or "off"))
  elseif cmd == "balanced" and tonumber(arg) then
    db.comparable = math.min(0.95, math.max(0.3, tonumber(arg) / 100))
    Print(("balanced pick needs at least %d%% of the top rank's amount"):format(db.comparable * 100 + 0.5))
    RW.Update()
  elseif cmd == "tbc" then
    db.tbcPenalty = not db.tbcPenalty
    Print("TBC lower-rank penalty " .. (db.tbcPenalty and "on" or "off (classic rules: only spells learned before 20 lose bonus)"))
    RW.Update()
  elseif cmd == "damage" or cmd == "heal" or cmd == "healing" then
    db.view = (cmd == "damage") and "damage" or "heal"
    frame.offset = 0
    frame:Show(); RenderWindow(RW.state)
  elseif cmd == "reset" then
    for k, v in pairs(DEFAULTS) do db[k] = v end
    frame:ClearAllPoints(); frame:SetPoint(db.point, UIParent, db.point, db.x, db.y)
    Print("reset.")
    RW.Update()
  elseif cmd == "help" then
    Print("/rw - window | damage | heal | tips | balanced <30-95> | tbc | reset")
  else
    frame:SetShown(not frame:IsShown())
  end
end
