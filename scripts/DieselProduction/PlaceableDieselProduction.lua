-- A shared grain bunker and a manual fuel barrel dispenser. All fuel transfers
-- run on the server; the ordinary production loading station handles refuelling.
PlaceableDieselProduction = {}
local DP = PlaceableDieselProduction
DP.SPEC_TABLE = "spec_" .. g_currentModName .. ".dieselProduction"
local SPEC = DP.SPEC_TABLE

function DP.prerequisitesPresent(specializations)
    return SpecializationUtil.hasSpecialization(PlaceableProductionPoint, specializations)
end

function DP.registerFunctions(placeableType)
    for name, callback in pairs({
        dieselProductionIsReady = DP.isReady,
        dieselProductionRequestBarrel = DP.requestBarrel,
        dieselProductionOnBarrelSpawned = DP.onBarrelSpawned,
        dieselProductionPlayerTrigger = DP.playerTrigger
    }) do
        SpecializationUtil.registerFunction(placeableType, name, callback)
    end
end

function DP.registerEventListeners(placeableType)
    for _, name in ipairs({"onLoad", "onPostLoad", "onFinalizePlacement", "onDelete"}) do
        SpecializationUtil.registerEventListener(placeableType, name, DP)
    end
end

function DP.registerXMLPaths(schema, basePath)
    schema:setXMLSpecializationType("DieselProduction")
    local key = basePath .. ".dieselProduction"
    schema:register(XMLValueType.NODE_INDEX, key .. "#playerTrigger", "Manual barrel dispenser trigger")
    schema:register(XMLValueType.FLOAT, key .. "#bunkerCapacity", "Shared capacity of all grain inputs", 10000)
    schema:register(XMLValueType.STRING, key .. "#grainFillTypes", "Fill types sharing the bunker", "SOYBEAN CANOLA SUNFLOWER")
    schema:register(XMLValueType.STRING, key .. ".barrelSpawner#modName", "Mod providing the barrel XML", "FS25_AbandonedTaiga_4x")
    PalletSpawner.registerXMLPaths(schema, key .. ".barrelSpawner")
    schema:setXMLSpecializationType()
end

function DP:onLoad(savegame)
    local spec = self[SPEC]
    spec.deleted = false
    spec.busy = false
    spec.nextRequestTime = 0
    spec.grainFillTypes = {}
    -- Editor staging roots remain in the I3D for reuse, but are never part of
    -- the placed building. Disable their bodies before Placeable adds physics.
    for index = 2, #self.components do
        local node = self.components[index].node
        setVisibility(node, false)
        I3DUtil.iterateRecursively(node, function(child)
            if getRigidBodyType(child) ~= RigidBodyType.NONE then
                removeFromPhysics(child)
                setRigidBodyType(child, RigidBodyType.NONE)
            end
        end, true)
    end
    local key = "placeable.dieselProduction"
    spec.bunkerCapacity = math.max(self.xmlFile:getValue(key .. "#bunkerCapacity", 10000), 1)
    for _, fillType in ipairs(g_fillTypeManager:getFillTypesByNames(
        self.xmlFile:getValue(key .. "#grainFillTypes", "SOYBEAN CANOLA SUNFLOWER"))) do
        spec.grainFillTypes[fillType] = true
    end
    spec.triggerNode = self.xmlFile:getValue(key .. "#playerTrigger", nil, self.components, self.i3dMappings)
    spec.activatable = DieselBarrelActivatable.new(self)
    if spec.triggerNode ~= nil then
        addTrigger(spec.triggerNode, "dieselProductionPlayerTrigger", self)
    end
end

function DP:onPostLoad(savegame)
    local spec = self[SPEC]
    local production = self.spec_productionPoint.productionPoint
    if production == nil or production.storage == nil then return end
    local storage = production.storage
    spec.storage = storage
    spec.originalGetFreeCapacity = storage.getFreeCapacity
    -- Only this placeable's storage is wrapped. DIESEL has its own capacity;
    -- the three grain types share one physical bunker even when mixed.
    storage.getFreeCapacity = function(target, fillType)
        local free = spec.originalGetFreeCapacity(target, fillType)
        if spec.grainFillTypes[fillType] then
            local used = 0
            for grainType in pairs(spec.grainFillTypes) do
                used = used + target:getFillLevel(grainType)
            end
            free = math.min(free, math.max(spec.bunkerCapacity - used, 0))
        end
        return free
    end
end

function DP:onFinalizePlacement()
    local spec = self[SPEC]
    if not self.isServer then return end
    -- PlacementUtil records world positions, so initialise after placement.
    local modName = self.xmlFile:getValue("placeable.dieselProduction.barrelSpawner#modName", "FS25_AbandonedTaiga_4x")
    local barrelDirectory = g_modNameToDirectory[modName]
    if barrelDirectory == nil then
        Logging.xmlError(self.xmlFile, "Diesel barrel provider mod '%s' is not loaded", modName)
        return
    end
    spec.spawner = PalletSpawner.new(barrelDirectory)
    if not spec.spawner:load(self.components, self.xmlFile,
        "placeable.dieselProduction.barrelSpawner", self.customEnvironment, self.i3dMappings) then
        spec.spawner:delete()
        spec.spawner = nil
        Logging.xmlError(self.xmlFile, "Unable to load diesel barrel dispenser")
        return
    end
    local pallet = spec.spawner:getSupportedFillTypes()[FillType.DIESEL]
    spec.barrelCapacity = pallet ~= nil and pallet.capacity or nil
end

function DP:isReady()
    local spec = self[SPEC]
    local production = self.spec_productionPoint ~= nil and self.spec_productionPoint.productionPoint or nil
    if spec == nil or spec.deleted or production == nil or production.isFinalized == false then return false end
    local construction = self.spec_constructible
    return construction == nil or (construction.stateIndex ~= nil and construction.stateIndex > 0
        and construction.stateTransitions[construction.stateIndex] == nil)
end

local function reply(placeable, connection, key)
    if connection ~= nil then
        connection:sendEvent(DieselBarrelEvent.newResult(placeable, key))
    else
        DieselBarrelEvent.showResult(placeable, key)
    end
end

function DP:requestBarrel(connection)
    local spec = self[SPEC]
    if not self.isServer or spec == nil then return end
    local player = connection ~= nil and g_currentMission.playerSystem:getPlayerByConnection(connection) or g_localPlayer
    if player == nil or player:getIsInVehicle()
        or not g_currentMission.accessHandler:canPlayerAccess(self, player) then
        reply(self, connection, "dieselProduction_noAccess")
        return
    end
    if spec.triggerNode == nil then return end
    local x, y, z = getWorldTranslation(player.rootNode)
    local tx, ty, tz = getWorldTranslation(spec.triggerNode)
    if MathUtil.vector3Length(x - tx, y - ty, z - tz) > 5 then return end
    if not self:dieselProductionIsReady() or spec.spawner == nil or spec.barrelCapacity == nil then
        reply(self, connection, "dieselProduction_notReady")
        return
    end
    if spec.busy or g_time < spec.nextRequestTime then
        reply(self, connection, "dieselProduction_busy")
        return
    end
    if spec.storage:getFillLevel(FillType.DIESEL) + 0.001 < spec.barrelCapacity then
        reply(self, connection, "dieselProduction_notEnoughDiesel")
        return
    end
    spec.busy = true
    spec.connection = connection
    spec.requestFarmId = self:getOwnerFarmId()
    spec.nextRequestTime = g_time + 1000
    spec.spawner:spawnPallet(spec.requestFarmId, FillType.DIESEL, self.dieselProductionOnBarrelSpawned, self)
end

function DP:onBarrelSpawned(pallet, status, fillType)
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
            and "dieselProduction_palletLimit" or "dieselProduction_spawnBlocked"
        reply(self, connection, key)
        return
    end
    -- Refuelling, selling, or ownership changes can happen during async spawn.
    -- Recheck stock before filling; until this point nothing has been debited.
    if not self:dieselProductionIsReady() or self:getOwnerFarmId() ~= spec.requestFarmId
        or spec.storage:getFillLevel(FillType.DIESEL) + 0.001 < spec.barrelCapacity then
        pallet:delete()
        reply(self, connection, "dieselProduction_notEnoughDiesel")
        return
    end
    pallet:emptyAllFillUnits(true)
    local fillUnitIndex = pallet:getFirstValidFillUnitToFill(FillType.DIESEL)
    local transferred = 0
    if fillUnitIndex ~= nil then
        transferred = pallet:addFillUnitFillLevel(spec.requestFarmId, fillUnitIndex,
            spec.barrelCapacity, FillType.DIESEL, ToolType.UNDEFINED)
    end
    if math.abs(transferred - spec.barrelCapacity) > 0.001 then
        pallet:delete()
        reply(self, connection, "dieselProduction_spawnBlocked")
        return
    end
    spec.storage:setFillLevel(spec.storage:getFillLevel(FillType.DIESEL) - transferred, FillType.DIESEL)
    reply(self, connection, "dieselProduction_barrelReady")
end

function DP:playerTrigger(triggerId, otherId, onEnter, onLeave)
    local spec = self[SPEC]
    if g_localPlayer == nil or otherId ~= g_localPlayer.rootNode then return end
    if onEnter then
        g_currentMission.activatableObjectsSystem:addActivatable(spec.activatable)
    elseif onLeave then
        g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
    end
end

function DP:onDelete()
    local spec = self[SPEC]
    spec.deleted = true
    if spec.activatable ~= nil then
        g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
    end
    if spec.triggerNode ~= nil then removeTrigger(spec.triggerNode) end
    if spec.storage ~= nil then spec.storage.getFreeCapacity = spec.originalGetFreeCapacity end
    -- PalletSpawner owns an async placement/load callback. Let an outstanding
    -- request finish: onBarrelSpawned will delete its orphan without touching fuel.
    if spec.spawner ~= nil then spec.spawner:delete() end
end

DieselBarrelActivatable = {}
local DieselBarrelActivatable_mt = Class(DieselBarrelActivatable)
function DieselBarrelActivatable.new(placeable)
    local self = setmetatable({}, DieselBarrelActivatable_mt)
    self.placeable = placeable
    self.activateText = g_i18n:getText("dieselProduction_spawnBarrel", placeable.customEnvironment)
    return self
end
function DieselBarrelActivatable:getIsActivatable()
    return self.placeable:dieselProductionIsReady() and g_localPlayer ~= nil
        and not g_localPlayer:getIsInVehicle()
        and g_currentMission.accessHandler:canPlayerAccess(self.placeable)
end
function DieselBarrelActivatable:run()
    if self.placeable.isServer then
        self.placeable:dieselProductionRequestBarrel(nil)
    else
        g_client:getServerConnection():sendEvent(DieselBarrelEvent.newRequest(self.placeable))
    end
end
function DieselBarrelActivatable:getDistance(x, y, z)
    local node = self.placeable[SPEC].triggerNode
    if node == nil or not entityExists(node) then return math.huge end
    local tx, ty, tz = getWorldTranslation(node)
    return MathUtil.vector3Length(x - tx, y - ty, z - tz)
end
