-- Path of Building
--
-- Module: Currency Rates
-- Turns Currency Exchange market data into currency values. Pure functions: no downloads, files or UI.
--

local M = {}

-- Currencies most others are traded against. Exalted matters in smaller leagues (HC), where most
-- currencies have no chaos or divine market at all.
local HUBS = { divine = true, chaos = true, exalted = true }
-- hubs valued against divine, in the order they are resolved
local HUB_ORDER = { "chaos", "exalted" }

---Maps Currency Exchange base type ids (e.g. Metadata/Items/Currency/CurrencyRerollRare)
---to trade site short ids (e.g. "chaos").
---@param static table trade2/data/static response
---@param currencyNames table<string, string> base type id -> display name
---@return table<string, string>
function M.ShortNamesById(static, currencyNames)
	local idByName = {}
	for id, name in pairs(currencyNames) do
		idByName[name] = id
	end
	local shortById = {}
	for _, entry in ipairs(static.result[1].entries) do
		-- Not every bulk trade item is exported as currency.
		local id = entry.id ~= "sep" and idByName[entry.text]
		if id then
			shortById[id] = entry.id
		end
	end
	return shortById
end

local function volumeOf(market, id)
	return tonumber((market.volume_traded or {})[id]) or 0
end

---Units of b paid per unit of a over the snapshot hour.
---Volume-weighted: lowest_ratio/highest_ratio are single extreme trades (chaos:divine read 1:1
---while ~26:1 traded), so their geometric mean is only a fallback for markets without volume.
---@return number?
local function marketPrice(market, aId, bId)
	local aVolume, bVolume = volumeOf(market, aId), volumeOf(market, bId)
	if aVolume > 0 and bVolume > 0 then
		return bVolume / aVolume
	end
	local lowest, highest = market.lowest_ratio or {}, market.highest_ratio or {}
	for _, ratio in ipairs({ lowest[aId] or 0, lowest[bId] or 0, highest[aId] or 0, highest[bId] or 0 }) do
		if ratio <= 0 then
			return nil
		end
	end
	return math.sqrt((lowest[bId] / lowest[aId]) * (highest[bId] / highest[aId]))
end

-- Keeps the most traded price of a currency in a hub (volume in units of the priced currency).
local function offerHubPrice(leagueEdges, currency, hub, price, volume)
	leagueEdges[currency] = leagueEdges[currency] or {}
	local current = leagueEdges[currency][hub]
	if not current or current.volume < volume then
		leagueEdges[currency][hub] = { price = price, volume = volume }
	end
end

-- edges[league][currency][hub] = { price = <hub units per currency unit>, volume = <currency units traded> }
local function addMarket(edges, market, shortById)
	local aId, bId = market.market_pair[1], market.market_pair[2]
	local a, b = shortById[aId], shortById[bId]
	if not a or not b or a == b or not (HUBS[a] or HUBS[b]) then
		return
	end
	local bPerA = marketPrice(market, aId, bId)
	if not bPerA then
		return
	end
	edges[market.league] = edges[market.league] or {}
	if HUBS[b] then
		offerHubPrice(edges[market.league], a, b, bPerA, volumeOf(market, aId))
	end
	if HUBS[a] then
		offerHubPrice(edges[market.league], b, a, 1 / bPerA, volumeOf(market, bId))
	end
end

-- Divine value through the most traded hub whose own divine value is known.
local function valueThroughBestHub(hubPrices, rates)
	local bestHub, bestEdge
	for hub, edge in pairs(hubPrices or {}) do
		if rates[hub] and (not bestEdge or edge.volume > bestEdge.volume) then
			bestHub, bestEdge = hub, edge
		end
	end
	return bestEdge and bestEdge.price * rates[bestHub]
end

-- Hubs are valued by their divine market (or through another hub), everything else by its most traded hub.
local function resolveLeague(leagueEdges)
	local rates = { divine = 1 }
	for _, hub in ipairs(HUB_ORDER) do
		local direct = leagueEdges[hub] and leagueEdges[hub].divine
		rates[hub] = direct and direct.price
	end
	for _, hub in ipairs(HUB_ORDER) do
		rates[hub] = rates[hub] or valueThroughBestHub(leagueEdges[hub], rates)
	end
	for currency, hubPrices in pairs(leagueEdges) do
		rates[currency] = rates[currency] or valueThroughBestHub(hubPrices, rates)
	end
	return rates
end

local function valuesMoreThanDivine(rates)
	for currency in pairs(rates) do
		if currency ~= "divine" then
			return true
		end
	end
	return false
end

---Values every currency in divines, per league.
---@param markets table[] Currency Exchange markets
---@param shortById table<string, string> from ShortNamesById
---@return table<string, table<string, number>> rates[league][currency] = divines per unit
function M.ComputeRates(markets, shortById)
	local edges = {}
	for _, market in ipairs(markets) do
		addMarket(edges, market, shortById)
	end
	local out = {}
	for league, leagueEdges in pairs(edges) do
		local rates = resolveLeague(leagueEdges)
		if valuesMoreThanDivine(rates) then
			out[league] = rates
		end
	end
	return out
end

return M
