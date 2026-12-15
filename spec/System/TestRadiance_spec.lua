-- Expected values come from in-game Radiance tooltips (level 12: Ignites as though dealing 332 to 498 Fire damage)
describe("TestRadiance", function()
	local BASE_FIRE_AVERAGE = (332 + 498) / 2
	local IGNITE_PER_SECOND = 0.2

	local function buildRadiance(supports, customMods)
		newBuild()
		build.skillsTab:PasteSocketGroup("Radiance 12/0  1\n" .. (supports or ""))
		build.configTab.input.enemyFireResist = 0
		build.configTab.input.customMods = customMods or ""
		build.configTab:BuildModList()
		runCallback("OnFrame")
		return build.calcsTab.mainOutput
	end

	local function assertNear(expected, actual)
		assert.True(math.abs(expected - actual) < 0.01, string.format("expected %.4f, got %.4f", expected, actual))
	end

	it("ignites without dealing hit damage", function()
		local output = buildRadiance()
		assert.are.equals(0, output.AverageHit)
		assert.are.equals(100, output.IgniteChanceOnHit)
		assert.are.equals(5, output.IgniteDuration)
		assertNear(BASE_FIRE_AVERAGE * IGNITE_PER_SECOND, output.IgniteDPS)
	end)

	it("scales its area by the full value of Light Radius", function()
		local output = buildRadiance(nil, "44% increased Light Radius")
		assertNear(1.44, output.AreaOfEffectMod)
	end)

	it("scales Ignite Magnitude by Light Radius with Radiant Grief", function()
		local output = buildRadiance(nil, "45% increased Light Radius\nIncreases and Reductions to Light Radius also apply to Ignite Magnitude")
		assertNear(BASE_FIRE_AVERAGE * IGNITE_PER_SECOND * 1.45, output.IgniteDPS)
	end)

	it("ignites with Searing Flame's less hit damage and more magnitude", function()
		local output = buildRadiance("Searing Flame III 1/0  1\n")
		assertNear(BASE_FIRE_AVERAGE * 0.6 * IGNITE_PER_SECOND * 2.5, output.IgniteDPS)
	end)

	it("parses Light Radius applying to Area of Effect at any percentage", function()
		local mods = modLib.parseMod("Increases and Reductions to Light Radius also apply to Area of Effect at 38% of their value")
		assert.are.equals("LightRadiusAppliesToAreaOfEffect", mods[1].name)
		assert.are.equals(38, mods[1].value)
	end)
end)
