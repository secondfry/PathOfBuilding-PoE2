describe("TradeQuery Currency Conversion", function()
	local mock_tradeQuery

	before_each(function()
		mock_tradeQuery = new("TradeQuery"):TradeQuery({ itemsTab = {} })
		-- keep rates in memory so tests neither read nor write the user's cache file
		mock_tradeQuery.currencyExchange = new("CurrencyExchange"):CurrencyExchange()
	end)

	describe("ConvertCurrencyToDivs", function()
		-- Pass: Calculates price in divs
		-- Fail: Wrong value or nil, indicating broken rounding/baseline logic
		it("handles chaos currency", function()
			mock_tradeQuery.currencyExchange:SetRealmRates("realm", { league = { chaos = 0.1 } }, os.time())
			mock_tradeQuery.pbRealm = "realm"
			mock_tradeQuery.pbLeague = "league"
			local result = mock_tradeQuery:ConvertCurrencyToDivs("chaos", 5)
			assert.are.equal(result, 0.5)
		end)

		-- Pass: Returns nil without crash
		-- Fail: Crashes or wrong value, indicating unhandled currencies, corrupting price conversions
		it("returns nil for unmapped", function()
			local result = mock_tradeQuery:ConvertCurrencyToDivs("exotic", 10)
			assert.is_nil(result)
		end)
	end)

	it("applies the Stat Value fallback when currency rates are missing", function()
		mock_tradeQuery.sortModes = { Price = "price", StatValue = "stat" }
		mock_tradeQuery.itemSortSelectionList = { "price" }
		mock_tradeQuery.pbItemSortSelectionIndex = 1
		mock_tradeQuery.resultTbl = { [1] = { { currency = "chaos", amount = 1 } } }
		mock_tradeQuery.sortedResultTbl = {}
		mock_tradeQuery.itemIndexTbl = {}
		mock_tradeQuery.totalPrice = {}
		mock_tradeQuery.controls.pbNotice = {}
		mock_tradeQuery.controls.priceButton1 = {}
		mock_tradeQuery.controls.fullPrice = {}
		mock_tradeQuery.SortFetchResults = function(_, _, mode)
			if mode == "price" then
				return nil, "MissingConversionRates"
			end
			return { { index = 1 } }
		end
		mock_tradeQuery.UpdateDropdownList = function() end

		mock_tradeQuery:UpdateControlsWithItems(1)

		assert.are.equals(1, mock_tradeQuery.sortedResultTbl[1][1].index)
		assert.are.equals(1, mock_tradeQuery.itemIndexTbl[1])
	end)

	describe("price sort without usable rates", function()
		before_each(function()
			mock_tradeQuery.sortModes = { Price = "price" }
			mock_tradeQuery.pbRealm = "realm"
			mock_tradeQuery.pbLeague = "league"
			mock_tradeQuery.resultTbl = { [1] = { { currency = "chaos", amount = 1 }, { currency = "regal", amount = 3 } } }
		end)

		local function reason()
			local sorted, errMsg, why = mock_tradeQuery:SortFetchResults(1, "price")
			assert.is_nil(sorted)
			assert.are.equal("MissingConversionRates", errMsg)
			return why
		end

		it("says when rates have not been downloaded", function()
			assert.are.equal("not downloaded yet", reason())
		end)

		it("says when the league has no rates", function()
			mock_tradeQuery.currencyExchange:SetRealmRates("realm", { other = { chaos = 0.1 } }, os.time())
			assert.are.equal("no rates for league 'league'", reason())
		end)

		it("names the currency without a rate", function()
			mock_tradeQuery.currencyExchange:SetRealmRates("realm", { league = { chaos = 0.1 } }, os.time())
			assert.are.equal("no rate for 'regal'", reason())
		end)
	end)

	describe("items already in the build", function()
		local owned = { owned = true, itemId = 7, item_string = "owned" }
		local paid = { currency = "divine", amount = 1, item_string = "paid" }

		local function sortByStatValuePrice(weights)
			mock_tradeQuery.sortModes = { StatValuePrice = "svp" }
			mock_tradeQuery.pbRealm = "poe2"
			mock_tradeQuery.pbLeague = "Standard"
			mock_tradeQuery.currencyExchange:SetRealmRates("poe2", { Standard = { divine = 1 } }, os.time())
			mock_tradeQuery.itemsTab = { build = { calcsTab = { GetMiscCalculator = function() end } } }
			mock_tradeQuery.GetResultEvaluation = function(_, _, index) return { { weight = weights[index] } } end
			local sorted = mock_tradeQuery:SortFetchResults(1, "svp")
			return mock_tradeQuery.resultTbl[1][sorted[1].index]
		end

		it("ranks a free item by its stats rather than as infinitely cheap", function()
			mock_tradeQuery.resultTbl = { [1] = { owned, paid } }

			assert.are.equal(paid, sortByStatValuePrice({ 1, 2 }))
		end)

		it("prefers the free item when the scores are equal", function()
			mock_tradeQuery.resultTbl = { [1] = { paid, owned } }

			assert.are.equal(owned, sortByStatValuePrice({ 2, 2 }))
		end)

		it("leaves free items out of the total price", function()
			assert.is_nil(mock_tradeQuery:GetResultPrice(owned))
			assert.are.same({ currency = "divine", amount = 1 }, mock_tradeQuery:GetResultPrice(paid))
		end)

		it("adds unequipped build items that fit the slot to the results", function()
			local buildItem = { id = 7, BuildRaw = function() return "owned" end }
			mock_tradeQuery.itemsTab = { GetUnequippedItems = function() return { buildItem } end }
			mock_tradeQuery.FilterToSafeItems = function(_, items) return items end
			mock_tradeQuery.UpdateControlsWithItems = function() end
			mock_tradeQuery.controls.pbNotice = { label = "" }
			local preparedCount

			mock_tradeQuery:ShowRowResults(1, { paid }, "Belt", function(items) preparedCount = #items return items end)

			-- owned items are used as they are, only trade items are prepared
			assert.are.equal(1, preparedCount)
			assert.are.equal(2, #mock_tradeQuery.resultTbl[1])
			assert.are.same({ owned = true, itemId = 7, id = "build:7", item_string = "owned" }, mock_tradeQuery.resultTbl[1][2])
			assert.is_truthy(mock_tradeQuery.controls.pbNotice.label:find("1 item from your build", 1, true))
		end)

		it("finds the items not equipped in the active set", function()
			local itemsTab = new("ItemsTab")
			local fake = {
				orderedSlots = { { selItemId = 1 }, { selItemId = 0 }, {} },
				itemOrderList = { 1, 2 },
				items = { [1] = { id = 1 }, [2] = { id = 2 } },
			}

			assert.are.same({ { id = 2 } }, itemsTab.GetUnequippedItems(fake))
		end)
	end)

	describe("BuildPriceSearches", function()
		local dkjson = require("dkjson")
		local function queryWithPrice(price)
			return { filters = { trade_filters = { filters = { price = price } } } }
		end
		local function priceOf(search)
			return dkjson.decode(search.query).query.filters.trade_filters.filters.price
		end

		before_each(function()
			mock_tradeQuery.pbRealm = "poe2"
			mock_tradeQuery.pbLeague = "HC"
		end)

		it("splits an exalted-equivalent max into exact currency searches", function()
			mock_tradeQuery.currencyExchange:SetRealmRates("poe2", { HC = { divine = 1, exalted = 0.02, chaos = 0.05 } }, os.time())

			local searches, note = mock_tradeQuery:BuildPriceSearches(queryWithPrice({ max = 5 }))

			assert.is_nil(note)
			assert.are.equal(2, #searches)
			assert.are.same({ option = "exalted", max = 5 }, priceOf(searches[1]))
			assert.are.same({ option = "chaos", max = 2 }, priceOf(searches[2]))
			assert.are.equal("2 chaos", searches[2].label)
		end)

		it("keeps a single search for an exact currency max", function()
			local searches, note = mock_tradeQuery:BuildPriceSearches(queryWithPrice({ option = "divine", max = 2 }))

			assert.is_nil(note)
			assert.are.equal(1, #searches)
			assert.are.same({ option = "divine", max = 2 }, priceOf(searches[1]))
		end)

		it("says why it used the trade site's conversion", function()
			local searches, note = mock_tradeQuery:BuildPriceSearches(queryWithPrice({ max = 5 }))

			assert.are.equal(1, #searches)
			assert.is_truthy(note:find("not downloaded yet", 1, true))
		end)
	end)

	it("sorts rows that fell back again once rates arrive", function()
		local resorted = {}
		mock_tradeQuery.pbRealm = "poe2"
		mock_tradeQuery.resultTbl = { [2] = { { currency = "chaos", amount = 1 } } }
		mock_tradeQuery.cxFallbackRows = { [2] = true }
		mock_tradeQuery.UpdateControlsWithItems = function(_, rowIdx) table.insert(resorted, rowIdx) end
		mock_tradeQuery.currencyExchange:SetRealmRates("poe2", { Standard = { chaos = 0.1 } }, os.time())

		mock_tradeQuery:PullCXData()

		assert.are.same({ 2 }, resorted)
		assert.are.same({}, mock_tradeQuery.cxFallbackRows)
	end)


	describe("PullCXData", function()
		local dkjson       = require("dkjson")

		-- base type ids the currency exchange uses
		local DIVINE       = "Metadata/Items/Currency/CurrencyModValues"
		local CHAOS        = "Metadata/Items/Currency/CurrencyRerollRare"
		local EXALT        = "Metadata/Items/Currency/CurrencyAddModToRare"
		local ALCH   = "Metadata/Items/Currency/CurrencyUpgradeToRare"

		-- static trade data: maps display name -> short trade id
		local static       = {
			result = { {
				entries = {
					{ id = "sep",          text = "" }, -- separator, must be ignored
					{ id = "divine",       text = "Divine Orb" },
					{ id = "chaos",        text = "Chaos Orb" },
					{ id = "exalted",      text = "Exalted Orb" },
					{ id = "alch",   text = "Orb of Alchemy" },
				}
			} }
		}

		local origDownloadPage, cxResponse

		before_each(function()
			mock_tradeQuery.pbRealm = "poe2"
			mock_tradeQuery.controls.pbNotice = {}
			origDownloadPage = launch.DownloadPage
			cxResponse = nil
			launch.DownloadPage = function(_, url, callback)
				if url == "https://www.pathofexile.com/api/trade2/data/static" then
					callback({ body = dkjson.encode(static) })
				elseif cxResponse then
					callback({ body = dkjson.encode(cxResponse) })
				end
			end
		end)

		after_each(function()
			launch.DownloadPage = origDownloadPage
		end)

		it("fetches currency exchange data without authentication", function()
			local requestedUrl
			local requestedParams
			launch.DownloadPage = function(_, url, callback, params)
				if url == "https://www.pathofexile.com/api/trade2/data/static" then
					callback({ body = dkjson.encode(static) })
				else
					requestedUrl = url
					requestedParams = params
					callback({ body = dkjson.encode({ markets = {} }) })
				end
			end

			mock_tradeQuery.pbRealm = "poe2"
			mock_tradeQuery:PullCXData()

			assert.is_truthy(requestedUrl:match("^https://web%.poecdn%.com/api/currency%-exchange/poe2/%d+$"))
			assert.is_nil(requestedParams)
		end)

		it("waits until a realm is selected", function()
			local fetched = false
			mock_tradeQuery.pbRealm = ""
			launch.DownloadPage = function()
				fetched = true
			end

			mock_tradeQuery:PullCXData()

			assert.is_false(fetched)
		end)

		-- Provide the currency exchange response returned by the download mock.
		local function mockCX(markets)
			cxResponse = { markets = markets }
		end

		it("converts a chained market to divine values", function()
			mockCX({
				-- exalt -> divine directly (1 exalt = 0.1 div)
				{
					league = "Standard",
					market_pair = { EXALT, DIVINE },
					volume_traded = { [EXALT] = 1000, [DIVINE] = 100 },
				},
				-- chaos -> divine directly (1 chaos = 0.005 div)
				{
					league = "Standard",
					market_pair = { CHAOS, DIVINE },
					volume_traded = { [CHAOS] = 2000, [DIVINE] = 10 },
				},
				-- alch -> chaos (1 alch = 0.2 chaos), needs a second hop to divine
				{
					league = "Standard",
					market_pair = { ALCH, CHAOS },
					volume_traded = { [ALCH] = 500, [CHAOS] = 100 },
				},
			})

			mock_tradeQuery:PullCXData()

			local rates = mock_tradeQuery.currencyExchange:GetLeagueRates("poe2", "Standard")
			assert.is_not_nil(rates)
			assert.are.equal(1, rates.divine)
			assert.are.equal(0.1, rates.exalted)
			assert.are.equal(0.005, rates.chaos)
			-- 0.2 chaos * 0.005 div/chaos = 0.001 div
			assert.are.equal(0.001, rates.alch)
		end)
		it("shows a notice on an API error response", function()
			cxResponse = { error = { message = "kaput" } }

			mock_tradeQuery:PullCXData()

			assert.are.equal("CX error: kaput", mock_tradeQuery.controls.pbNotice.label)
			assert.is_nil(mock_tradeQuery.currencyExchange:GetLeagueRates("poe2", "Standard"))
		end)

		it("does not refetch within the rate-limit window", function()
			mock_tradeQuery.currencyExchange:SetRealmRates("poe2", {}, os.time())
			local fetched = false
			launch.DownloadPage = function() fetched = true end

			mock_tradeQuery:PullCXData()

			assert.is_false(fetched)
		end)
	end)
	describe("GetTotalPriceString", function()
		-- Pass: Sums and formats correctly (e.g., "5 chaos, 10 div", should be most valuable currency first)
		-- Fail: Wrong string (e.g., unsorted/missing sums), indicating aggregation bug, misleading users on totals
		it("aggregates prices", function()
			-- check alphabetical sorting
			mock_tradeQuery.totalPrice = { { currency = "chaos", amount = 5 }, { currency = "div", amount = 10 }, {currency = "exalted", amount = 1} }
			local result = mock_tradeQuery:GetTotalPriceString()
			assert.are.equal(result, "1 exalted, 10 div, 5 chaos")

			-- check if they're sorted according to currency value
			mock_tradeQuery.pbRealm = "realm"
			mock_tradeQuery.pbLeague = "league"
			mock_tradeQuery.currencyExchange:SetRealmRates("realm", { league = { chaos = 0.1, exalted = 0.05, div = 1, mirror = 700 } }, os.time())
			local result = mock_tradeQuery:GetTotalPriceString()
			assert.are.equal(result, "10 div, 5 chaos, 1 exalted")

			-- check that missing currency values don't crash
			mock_tradeQuery.currencyExchange:SetRealmRates("realm", { league = { chaos = 0.1, exalted = 0.05, mirror = 700 } }, os.time())
			local result = mock_tradeQuery:GetTotalPriceString()
			assert.True(true)
		end)
	end)
end)
