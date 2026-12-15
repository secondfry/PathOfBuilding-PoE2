-- Path of Building
--
-- Class: Currency Exchange
-- Downloads and holds Currency Exchange rates per realm.
--

local dkjson = require "dkjson"
local currencyRates = require("Classes.CurrencyRates")

local STATIC_URL = "https://www.pathofexile.com/api/trade2/data/static"
local SNAPSHOT_URL = "https://web.poecdn.com/api/currency-exchange"
local HOUR_SECONDS = 60 * 60
-- The exchange publishes hourly snapshots, so refetching sooner returns the same data.
local REFRESH_SECONDS = 61 * 60

---@class CurrencyExchange
local CurrencyExchangeClass = newClass("CurrencyExchange")

function CurrencyExchangeClass:CurrencyExchange()
	-- realms[realm] = { timestamp = <os.time of download>, leagues = { [league] = { [currency] = divines } } }
	self.realms = {}
	return self
end

---@param leagues table<string, table<string, number>> rates[league][currency] = divines per unit
---@param timestamp integer os.time() the rates were downloaded at
function CurrencyExchangeClass:SetRealmRates(realm, leagues, timestamp)
	self.realms[realm] = { leagues = leagues, timestamp = timestamp }
end

---@return table<string, number>? rates currency -> divines per unit
function CurrencyExchangeClass:GetLeagueRates(realm, league)
	local realmRates = self.realms[realm]
	return realmRates and realmRates.leagues[league]
end

function CurrencyExchangeClass:IsFresh(realm, now)
	local realmRates = self.realms[realm]
	return realmRates ~= nil and now - realmRates.timestamp < REFRESH_SECONDS
end

-- URL of the last complete hourly snapshot
local function snapshotUrl(realm, now)
	local url = SNAPSHOT_URL
	if realm ~= "pc" then
		url = url .. "/" .. realm
	end
	return url .. "/" .. ((math.floor(now / HOUR_SECONDS) - 1) * HOUR_SECONDS)
end

---Downloads the realm's rates unless the ones held are still current.
---@param onDone fun(errMsg: string?) called once, when finished
function CurrencyExchangeClass:Refresh(realm, onDone)
	local now = os.time()
	if self:IsFresh(realm, now) then
		return onDone()
	end
	-- short names for each item id
	launch:DownloadPage(STATIC_URL, function(response, errMsg)
		if errMsg then
			return onDone("Error: " .. tostring(errMsg))
		end
		local static = dkjson.decode(response.body)
		if not static then
			return onDone("Could not decode static trade data")
		end
		launch:DownloadPage(snapshotUrl(realm, now), function(response, errMsg)
			if errMsg then
				return onDone("Error: " .. tostring(errMsg))
			end
			local json = dkjson.decode(response.body)
			if not json then
				return onDone("Malformed CX API response")
			end
			if json.error then
				return onDone("CX error: " .. json.error.message)
			end
			local success, leagues = pcall(function()
				local shortById = currencyRates.ShortNamesById(static, require("Data.CurrencyNames"))
				return currencyRates.ComputeRates(json.markets, shortById)
			end)
			if not success then
				ConPrintf("CX error: %s", leagues)
				return onDone("Failed to process CX response")
			end
			self:SetRealmRates(realm, leagues, now)
			onDone()
		end)
	end)
end
