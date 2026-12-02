-- Manual 1,000 L seed big bags, filled from production storage on the server.
PlaceableSeedBagDispenser = {}
local SB = PlaceableSeedBagDispenser
SB.SPEC_TABLE = "spec_" .. g_currentModName .. ".seedBagDispenser"
local SPEC = SB.SPEC_TABLE

function SB.prerequisitesPresent(specializations)
    return SpecializationUtil.hasSpecialization(PlaceableProductionPoint, specializations)
end

function SB.registerFunctions(placeableType)
    for name, callback in pairs({
        seedBagDispenserIsReady = SB.isReady,
        seedBagDispenserRequestBag = SB.requestBag,
        seedBagDispenserOnBagSpawned = SB.onBagSpawned,
        seedBagDispenserPlayerTrigger = SB.playerTrigger
    }) do
        SpecializationUtil.registerFunction(placeableType, name, callback)
    end
end

function SB.registerEventListeners(placeableType)
    for _, name in ipairs({"onLoad", "onPostLoad", "onFinalizePlacement", "onDelete"}) do
        SpecializationUtil.registerEventListener(placeableType, name, SB)
    end
end

function SB.registerXMLPaths(schema, basePath)
    schema:setXMLSpecializationType("SeedBagDispenser")
    local key = basePath .. ".seedBagDispenser"
    schema:register(XMLValueType.NODE_INDEX, key .. "#playerTrigger", "Manual bag dispenser trigger")
    PalletSpawner.registerXMLPaths(schema, key .. ".bagSpawner")
    schema:setXMLSpecializationType()
end

function SB:onLoad(savegame)
    local spec = self[SPEC]
    spec.deleted = false
    spec.busy = false
    spec.nextRequestTime = 0
    local key = "placeable.seedBagDispenser"
    spec.triggerNode = self.xmlFile:getValue(key .. "#playerTrigger", nil, self.components, self.i3dMappings)
    spec.activatable = SeedBagActivatable.new(self)
    if spec.triggerNode ~= nil then
        addTrigger(spec.triggerNode, "seedBagDispenserPlayerTrigger", self)
    end
end

function SB:onPostLoad(savegame)
    local spec = self[SPEC]
    local production = self.spec_productionPoint.productionPoint
    if production == nil or production.storage == nil then return end
    spec.storage = production.storage
end

function SB:onFinalizePlacement()
    local spec = self[SPEC]
    if not self.isServer then return end
    -- PlacementUtil records world positions, so initialise after placement.
    spec.spawner = PalletSpawner.new(self.baseDirectory)
    if not spec.spawner:load(self.components, self.xmlFile,
        "placeable.seedBagDispenser.bagSpawner", self.customEnvironment, self.i3dMappings) then
        spec.spawner:delete()
        spec.spawner = nil
        Logging.xmlError(self.xmlFile, "Unable to load seed big-bag dispenser")
        return
    end
    local pallet = spec.spawner:getSupportedFillTypes()[FillType.SEEDS]
    spec.bagCapacity = pallet ~= nil and pallet.capacity or nil
end

function SB:isReady()
    local spec = self[SPEC]
    local production = self.spec_productionPoint ~= nil and self.spec_productionPoint.productionPoint or nil
    if spec == nil or spec.deleted or production == nil or production.isFinalized == false then return false end
    local construction = self.spec_constructible
    return construction == nil or (construction.stateIndex ~= nil and construction.stateIndex > 0
        and construction.stateTransitions[construction.stateIndex] == nil)
end

local function reply(placeable, connection, key)
    if connection ~= nil then
        connection:sendEvent(SeedBagEvent.newResult(placeable, key))
    else
        SeedBagEvent.showResult(placeable, key)
    end
end

function SB:requestBag(connection)
    local spec = self[SPEC]
    if not self.isServer or spec == nil then return end
    local player
    if connection ~= nil then
        player = g_currentMission.playerSystem:getPlayerByConnection(connection)
    else
        player = g_localPlayer
    end
    if player == nil or player:getIsInVehicle()
        or not g_currentMission.accessHandler:canPlayerAccess(self, player) then
        reply(self, connection, "seedBagDispenser_noAccess")
        return
    end
    if spec.triggerNode == nil then return end
    local x, y, z = getWorldTranslation(player.rootNode)
    local tx, ty, tz = getWorldTranslation(spec.triggerNode)
    if MathUtil.vector3Length(x - tx, y - ty, z - tz) > 5 then return end
    if not self:seedBagDispenserIsReady() or spec.spawner == nil or spec.bagCapacity == nil or spec.storage == nil then
        reply(self, connection, "seedBagDispenser_notReady")
        return
    end
    if spec.busy or g_time < spec.nextRequestTime then
        reply(self, connection, "seedBagDispenser_busy")
        return
    end
    if spec.storage:getFillLevel(FillType.SEEDS) + 0.001 < spec.bagCapacity then
        reply(self, connection, "seedBagDispenser_notEnoughSeeds")
        return
    end
    spec.busy = true
    spec.connection = connection
    spec.requestFarmId = self:getOwnerFarmId()
    spec.nextRequestTime = g_time + 1000
    spec.spawner:spawnPallet(spec.requestFarmId, FillType.SEEDS, self.seedBagDispenserOnBagSpawned, self)
end

function SB:onBagSpawned(pallet, status, fillType)
    local spec = self[SPEC]
    if spec == nil or spec.deleted then
        if pallet ~= nil then pallet:delete() end
        return
    end
    local connection = spec.connection
    spec.connection = nil
    spec.busy = false
    spec.nextRequestTime = g_time + 1000
    if pallet == nil or status ~= PalletSpawner.RESULT_SUCCESS then
        if pallet ~= nil then pallet:delete() end
        local key = status == PalletSpawner.PALLET_LIMITED_REACHED
            and "seedBagDispenser_palletLimit" or "seedBagDispenser_spawnBlocked"
        reply(self, connection, key)
        return
    end
    -- Bulk loading, selling, or ownership changes can happen during async spawn.
    -- Recheck stock before filling; until this point nothing has been debited.
    if not self:seedBagDispenserIsReady() or self:getOwnerFarmId() ~= spec.requestFarmId
        or spec.storage:getFillLevel(FillType.SEEDS) + 0.001 < spec.bagCapacity then
        pallet:delete()
        reply(self, connection, "seedBagDispenser_notEnoughSeeds")
        return
    end
    pallet:emptyAllFillUnits(true)
    local fillUnitIndex = pallet:getFirstValidFillUnitToFill(FillType.SEEDS)
    local transferred = 0
    if fillUnitIndex ~= nil then
        transferred = pallet:addFillUnitFillLevel(spec.requestFarmId, fillUnitIndex,
            spec.bagCapacity, FillType.SEEDS, ToolType.UNDEFINED)
    end
    if math.abs(transferred - spec.bagCapacity) > 0.001 then
        pallet:delete()
        reply(self, connection, "seedBagDispenser_spawnBlocked")
        return
    end
    spec.storage:setFillLevel(spec.storage:getFillLevel(FillType.SEEDS) - transferred, FillType.SEEDS)
    reply(self, connection, "seedBagDispenser_bagReady")
end

function SB:playerTrigger(triggerId, otherId, onEnter, onLeave)
    local spec = self[SPEC]
    if g_localPlayer == nil or otherId ~= g_localPlayer.rootNode then return end
    if onEnter then
        g_currentMission.activatableObjectsSystem:addActivatable(spec.activatable)
    elseif onLeave then
        g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
    end
end

function SB:onDelete()
    local spec = self[SPEC]
    spec.deleted = true
    if spec.activatable ~= nil then
        g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
    end
    if spec.triggerNode ~= nil then removeTrigger(spec.triggerNode) end
    -- PalletSpawner owns an async placement/load callback. Let an outstanding
    -- request finish: onBagSpawned will delete its orphan without touching seeds.
    if spec.spawner ~= nil then spec.spawner:delete() end
end

SeedBagActivatable = {}
local SeedBagActivatable_mt = Class(SeedBagActivatable)
function SeedBagActivatable.new(placeable)
    local self = setmetatable({}, SeedBagActivatable_mt)
    self.placeable = placeable
    self.activateText = g_i18n:getText("seedBagDispenser_spawnBag", placeable.customEnvironment)
    return self
end
function SeedBagActivatable:getIsActivatable()
    return self.placeable:seedBagDispenserIsReady() and g_localPlayer ~= nil
        and not g_localPlayer:getIsInVehicle()
        and g_currentMission.accessHandler:canPlayerAccess(self.placeable)
end
function SeedBagActivatable:run()
    if self.placeable.isServer then
        self.placeable:seedBagDispenserRequestBag(nil)
    else
        g_client:getServerConnection():sendEvent(SeedBagEvent.newRequest(self.placeable))
    end
end
function SeedBagActivatable:getDistance(x, y, z)
    local node = self.placeable[SPEC].triggerNode
    if node == nil or not entityExists(node) then return math.huge end
    local tx, ty, tz = getWorldTranslation(node)
    return MathUtil.vector3Length(x - tx, y - ty, z - tz)
end
