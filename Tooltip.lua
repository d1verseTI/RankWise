-- Tooltip.lua: rank advice in spell tooltips (spellbook and action bars).
--
--   RankWise                         Most efficient
--   This rank (Rank 3)        512 heal · 1.06/mana
--   Max (Rank 5)       820 (+60%) · 0.86/mana (-19%)
--
-- Obsolete ranks say which rank to use instead; smaller heal ranks say how
-- much missing health they're the cheapest cover for.

local _, RW = ...
local Safe = RW.Safe

local GOLD, BLUE, GREEN, GREY = "|cffffd100", "|cff66ccff", "|cff99ff99", "|cffaaaaaa"
local SEP = " · "

local ROLE_COLOR = { both = GOLD, max = GOLD, eff = BLUE, balanced = GREEN, obsolete = GREY, only = GREY, smaller = GREY }
local ROLE_TITLE = {
  only = "Only rank", both = "Max and most efficient", max = "Max rank",
  eff = "Most efficient", balanced = "Balanced pick", obsolete = "Obsolete",
  smaller = "Smaller, cheaper",
}

local function Pct(a, b) return math.floor((a / b - 1) * 100 + 0.5) end
local function Signed(n) return n > 0 and ("+" .. n .. "%") or (n .. "%") end

local function Stats(r)
  return ("%.0f %s" .. SEP .. "%.2f/mana" .. SEP .. "%.0f/sec"):format(
    r.amount, r.kind == "heal" and "heal" or "dmg", r.perMana, r.perSec)
end

-- A rank compared with `base`: "820 (+60%) · 0.86/mana (-19%)"
local function Versus(r, base)
  return ("%.0f %s" .. SEP .. "%.2f/mana %s"):format(
    r.amount, GREY .. "(" .. Signed(Pct(r.amount, base.amount)) .. ")|r",
    r.perMana, GREY .. "(" .. Signed(Pct(r.perMana, base.perMana)) .. ")|r")
end

local function AddLines(tt, spellID)
  local db, st = RW.db, RW.state
  if not (db and db.tips and st and spellID) then return end
  local r = st.byID[spellID]
  local g = r and r.group
  if not g then
    -- A rank we didn't see (or an action button holding the base spell):
    -- describe the spell from its top rank.
    local name = RW.SpellInfo(spellID)
    g = name and st.byName[name]
    if not g then return end
    r = g.top
  end

  local role = r.role and ((ROLE_COLOR[r.role] or "") .. ROLE_TITLE[r.role] .. "|r")
    or (("Rank %d of %d"):format(r.rankNum or 0, #g.ranks))
  tt:AddLine(" ")
  tt:AddDoubleLine("|cff33ff99RankWise|r", role)
  tt:AddDoubleLine(("This rank (%s)"):format(RW.RankLabel(r)), Stats(r), 0.8, 0.8, 0.8, 1, 1, 1)
  if #g.ranks == 1 then tt:Show(); return end

  if r.obsolete then
    tt:AddDoubleLine(("Use %s instead"):format(RW.RankLabel(r.obsolete)), Versus(r.obsolete, r), 1, 0.5, 0.25, 1, 1, 1)
  elseif r.kind == "heal" and not r.aoe then
    -- The cheapest rank that heals what's missing wastes no mana on overhealing.
    local from = r.below and r.below.amount or 0
    local text = r == g.top and ("more than %.0f"):format(from) or ("%.0f to %.0f"):format(from, r.amount)
    tt:AddDoubleLine("Cheapest when target misses", text, 0.8, 0.8, 0.8, 1, 1, 1)
  end
  local shown = { [r] = true, [r.obsolete or r] = true }
  local function Other(label, o, color)
    if o and not shown[o] then
      shown[o] = true
      tt:AddDoubleLine(color .. label .. "|r " .. GREY .. "(" .. RW.RankLabel(o) .. ")|r", Versus(o, r), 0.8, 0.8, 0.8, 1, 1, 1)
    end
  end
  Other(g.eff == g.top and "Max + most efficient" or "Max", g.top, GOLD)
  Other("Most efficient", g.eff, BLUE)
  Other("Balanced", g.balanced, GREEN)
  tt:Show()
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Spell, function(tt, data)
    if tt ~= GameTooltip or not data then return end
    pcall(AddLines, tt, Safe(data.id))
  end)
else
  GameTooltip:HookScript("OnTooltipSetSpell", function(tt)
    local ok, _, id = pcall(tt.GetSpell, tt)
    if ok then pcall(AddLines, tt, Safe(id)) end
  end)
end
