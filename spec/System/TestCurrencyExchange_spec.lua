describe("CurrencyExchange", function()
	local dkjson = require("dkjson")
	local DIVINE = "Metadata/Items/Currency/CurrencyModValues"
	local EXALT = "Metadata/Items/Currency/CurrencyAddModToRare"
	local cachePath = "CurrencyExchangeCache_spec.json"

	local static = { result = { { entries = {
		{ id = "divine", text = "Divine Orb" },
		{ id = "exalted", text = "Exalted Orb" },
	} } } }
	-- 10 exalted per divine, however the rate is computed
	local markets = { {
		league = "Standard",
		market_pair = { EXALT, DIVINE },
		volume_traded = { [EXALT] = 1000, [DIVINE] = 100 },
		lowest_ratio = { [EXALT] = 10, [DIVINE] = 1 },
		highest_ratio = { [EXALT] = 10, [DIVINE] = 1 },
		highest_stock = { [EXALT] = 100, [DIVINE] = 10 },
	} }

	local origDownloadPage, downloads, failDownloads

	before_each(function()
		os.remove(cachePath)
		downloads = 0
		failDownloads = false
		origDownloadPage = launch.DownloadPage
		launch.DownloadPage = function(_, url, callback)
			downloads = downloads + 1
			if failDownloads then
				return callback(nil, "Connection timed out")
			end
			local body = url:find("data/static") and static or { markets = markets }
			callback({ body = dkjson.encode(body) })
		end
	end)

	after_each(function()
		launch.DownloadPage = origDownloadPage
		os.remove(cachePath)
	end)

	local function refresh(exchange)
		local result = "not called"
		exchange:Refresh("poe2", function(errMsg) result = errMsg end)
		return result
	end

	it("keeps downloaded rates for the next start", function()
		refresh(new("CurrencyExchange"):CurrencyExchange(cachePath))
		downloads = 0

		local restarted = new("CurrencyExchange"):CurrencyExchange(cachePath)
		assert.is_nil(refresh(restarted))

		assert.are.equal(0, downloads)
		assert.are.equal(0.1, restarted:GetLeagueRates("poe2", "Standard").exalted)
	end)

	it("falls back to stale cached rates when the download fails", function()
		local first = new("CurrencyExchange"):CurrencyExchange(cachePath)
		refresh(first)
		first.realms.poe2.timestamp = os.time() - 5 * 3600
		first:SaveCache("poe2")
		failDownloads = true

		local restarted = new("CurrencyExchange"):CurrencyExchange(cachePath)
		local errMsg = refresh(restarted)

		assert.are.equal("Error: Connection timed out", errMsg)
		assert.are.equal(0.1, restarted:GetLeagueRates("poe2", "Standard").exalted)
		assert.is_true(restarted:GetAgeSeconds("poe2") >= 5 * 3600)
	end)

	it("ignores a cache written by another version", function()
		local file = io.open(cachePath, "w")
		file:write(dkjson.encode({ poe2 = { version = -1, timestamp = os.time(), leagues = { Standard = { exalted = 1 } } } }))
		file:close()
		failDownloads = true

		local exchange = new("CurrencyExchange"):CurrencyExchange(cachePath)
		refresh(exchange)

		assert.is_nil(exchange:GetLeagueRates("poe2", "Standard"))
	end)

	it("downloads instead of trusting a fresh cache in another layout", function()
		-- same version and timestamp, but leagues stored directly under the realm
		local file = io.open(cachePath, "w")
		file:write(dkjson.encode({ poe2 = { version = 2, timestamp = os.time(), Standard = { exalted = 1 } } }))
		file:close()

		local exchange = new("CurrencyExchange"):CurrencyExchange(cachePath)
		refresh(exchange)

		assert.are.equal(2, downloads)
		assert.are.equal(0.1, exchange:GetLeagueRates("poe2", "Standard").exalted)
	end)

	it("writes no file without a cache path", function()
		refresh(new("CurrencyExchange"):CurrencyExchange())

		assert.is_nil(io.open(cachePath, "r"))
	end)
end)
