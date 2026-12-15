-- Path of Building
--
-- Module: Currency Rates
-- Turns Currency Exchange market data into currency values. Pure functions: no downloads, files or UI.
--

local M = {}

local generalCurrencies = {
	["Metadata/Items/Currency/CurrencyModValues"] = true,
	["Metadata/Items/Currency/CurrencyRerollRare"] = true
}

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

---Values every currency in divines, per league.
---@param markets table[] Currency Exchange markets
---@param shortById table<string, string> from ShortNamesById
---@return table<string, table<string, number>> rates[league][currency] = divines per unit
function M.ComputeRates(markets, shortById)
	local out = {}
	for _, entry in ipairs(markets) do
		local league = entry.league
		if not out[league] then
			out[league] = {}
		end
		local leagueOut = out[league]

		local fromID = entry.market_pair[1]
		local toID = entry.market_pair[2]

		-- Normalize entries to price each currency in chaos or divines.
		if generalCurrencies[fromID] and toID ~= "Metadata/Items/Currency/CurrencyModValues" then
			fromID, toID = toID, fromID
		end

		local fromShort = shortById[fromID]
		local toShort = shortById[toID]
		if not fromShort or not generalCurrencies[toID] or entry.lowest_ratio[fromID] == 0 then
			goto CXContinue
		end

		local newEntry = {
			currency = toShort,
			price = entry.lowest_ratio[toID] / entry.lowest_ratio[fromID],
			stock = entry.highest_stock[fromID]
		}
		-- Only keep the most popular option.
		if not leagueOut[fromShort] or leagueOut[fromShort].stock < newEntry.stock then
			leagueOut[fromShort] = newEntry
		end
		::CXContinue::
	end

	-- Convert any chaos prices to divine equivalent prices.
	for leagueName, leagueEntries in pairs(out) do
		for from, to in pairs(leagueEntries) do
			if to.currency ~= "divine" then
				local divEntry = leagueEntries[to.currency]
				if not divEntry then
					leagueEntries[from] = nil
				else
					leagueEntries[from] = divEntry.price * to.price
				end
			end
		end
		for from, to in pairs(leagueEntries) do
			if type(to) == "table" then
				leagueEntries[from] = to.price
			end
		end
		if not next(leagueEntries) then
			out[leagueName] = nil
		else
			leagueEntries.divine = 1
		end
	end

	return out
end

return M
