-- Run with Lua 5.4+ (or Lupa). Engine interfaces are small fakes; production
-- and dispenser code is loaded unchanged by the Python validation runner.
local DP = PlaceableDieselProduction
local SPEC = DP.SPEC_TABLE
local tests = 0
local function check(value, message)
    assert(value, message)
    tests = tests + 1
end

local function fixture(stock)
    g_time = 10000
    local p = {isServer = true, customEnvironment = 'test', ownerFarmId = 1}
    function p:getOwnerFarmId() return self.ownerFarmId end
    p.dieselProductionIsReady = DP.isReady
    p.dieselProductionRequestBarrel = DP.requestBarrel
    p.dieselProductionOnBarrelSpawned = DP.onBarrelSpawned
    p.spec_constructible = {stateIndex = 6, stateTransitions = {1, 2, 3, 4, 5}}
    local storage = {levels = {[1]=stock, [2]=0, [3]=0, [4]=0},
        capacities = {[1]=25000, [2]=10000, [3]=10000, [4]=10000}}
    function storage:getFillLevel(ft) return self.levels[ft] end
    function storage:setFillLevel(level, ft) self.levels[ft] = level end
    function storage:getFreeCapacity(ft) return self.capacities[ft] - self.levels[ft] end
    p.spec_productionPoint = {productionPoint = {isFinalized = true, storage = storage}}
    local spec = {storage=storage, barrelCapacity=600, triggerNode={0,0,0},
        bunkerCapacity=10000, grainFillTypes={[2]=true,[3]=true,[4]=true},
        nextRequestTime=0, busy=false, deleted=false}
    p[SPEC] = spec
    spec.spawner = {requests=0}
    function spec.spawner:spawnPallet(farm, ft, cb, target)
        self.requests = self.requests + 1
        self.callback, self.target = cb, target
    end
    g_localPlayer = {rootNode={0,0,0}, farmId=1}
    function g_localPlayer:getIsInVehicle() return self.inVehicle == true end
    g_currentMission = {
        accessHandler={canPlayerAccess=function(_, object, player)
            return (player or g_localPlayer).farmId == object:getOwnerFarmId()
        end},
        playerSystem={getPlayerByConnection=function(_, connection) return connection.player end},
        showBlinkingWarning=function(_, message) p.lastMessage=message end
    }
    return p, storage, spec
end
local function barrel(maxFill)
    local b = {level=600, deleted=false, capacity=maxFill or 600}
    function b:delete() self.deleted=true end
    function b:emptyAllFillUnits(ignoreDelete) assert(ignoreDelete); self.level=0 end
    function b:getFirstValidFillUnitToFill(ft) return 1 end
    function b:addFillUnitFillLevel(farm, index, amount, ft)
        self.level=math.min(amount,self.capacity)
        return self.level
    end
    return b
end

do
    local p,s,spec=fixture(1200)
    p:dieselProductionRequestBarrel(nil)
    check(spec.busy and spec.spawner.requests==1 and s:getFillLevel(1)==1200,
        'spawn request must not debit fuel')
    p:dieselProductionRequestBarrel(nil)
    check(spec.spawner.requests==1, 'duplicate requests must not queue a second barrel')
    local b=barrel()
    spec.spawner.callback(spec.spawner.target,b,PalletSpawner.RESULT_SUCCESS,1)
    check(b.level==600 and not b.deleted and s:getFillLevel(1)==600 and not spec.busy,
        'success must transfer exactly one barrel and subtract exactly its content')
end
do
    local p,s,spec=fixture(600)
    p:dieselProductionRequestBarrel(nil)
    local b=barrel()
    p:dieselProductionOnBarrelSpawned(b,PalletSpawner.RESULT_SUCCESS,1)
    check(s:getFillLevel(1)==0 and b.level==600, 'exact barrel stock must be usable')
end
for _,status in ipairs({PalletSpawner.RESULT_NO_SPACE,PalletSpawner.PALLET_LIMITED_REACHED,
    PalletSpawner.RESULT_ERROR_LOADING_PALLET}) do
    local p,s,spec=fixture(1000)
    p:dieselProductionRequestBarrel(nil)
    p:dieselProductionOnBarrelSpawned(nil,status,1)
    check(s:getFillLevel(1)==1000 and not spec.busy, 'failed spawn must leave fuel untouched')
end
do
    local p,s,spec=fixture(599)
    p:dieselProductionRequestBarrel(nil)
    check(spec.spawner.requests==0 and s:getFillLevel(1)==599, 'insufficient fuel')
end
do
    local p,s,spec=fixture(1000)
    p:dieselProductionRequestBarrel(nil)
    s:setFillLevel(400,1) -- a vehicle refuels while placement is pending
    local b=barrel()
    p:dieselProductionOnBarrelSpawned(b,PalletSpawner.RESULT_SUCCESS,1)
    check(b.deleted and s:getFillLevel(1)==400, 'concurrent refuel must not create free diesel')
end
do
    local p,s,spec=fixture(1000)
    p:dieselProductionRequestBarrel(nil)
    local b=barrel(300)
    p:dieselProductionOnBarrelSpawned(b,PalletSpawner.RESULT_SUCCESS,1)
    check(b.deleted and s:getFillLevel(1)==1000, 'unexpected partial fill must roll back the barrel')
end
do
    local p,s,spec=fixture(1000)
    p:dieselProductionRequestBarrel(nil)
    p.ownerFarmId=2
    local b=barrel()
    p:dieselProductionOnBarrelSpawned(b,PalletSpawner.RESULT_SUCCESS,1)
    check(b.deleted and s:getFillLevel(1)==1000, 'ownership changed during spawn')
end
do
    local p,s,spec=fixture(1000)
    p:dieselProductionRequestBarrel(nil)
    spec.deleted=true
    local b=barrel()
    p:dieselProductionOnBarrelSpawned(b,PalletSpawner.RESULT_SUCCESS,1)
    check(b.deleted and s:getFillLevel(1)==1000, 'deleted placeable must not leave an orphan barrel')
end
for _,case in ipairs({'access','distance','vehicle','construction','finalization'}) do
    local p,s,spec=fixture(1000)
    if case=='access' then g_localPlayer.farmId=2 end
    if case=='distance' then g_localPlayer.rootNode={100,0,0} end
    if case=='vehicle' then g_localPlayer.inVehicle=true end
    if case=='construction' then p.spec_constructible.stateIndex=1 end
    if case=='finalization' then p.spec_productionPoint.productionPoint.isFinalized=false end
    p:dieselProductionRequestBarrel(nil)
    check(spec.spawner.requests==0 and s:getFillLevel(1)==1000, 'request rejected: '..case)
end
do
    local p,s,spec=fixture(25000)
    DP.onPostLoad(p)
    s.levels[2],s.levels[3]=6000,3000
    check(s:getFreeCapacity(4)==1000, 'grains share capacity despite independent stock counters')
    check(s:getFreeCapacity(1)==0, 'grain does not alter independent diesel capacity')
    s.levels[2]=7000
    check(s:getFreeCapacity(3)==0, 'full mixed bunker rejects additional crop')
    s.levels[1]=0
    check(s:getFreeCapacity(3)==0 and s:getFreeCapacity(1)==25000,
        'removing diesel must not release grain space')
    s.levels[2]=2000 -- return grain to a trailer
    check(s:getFreeCapacity(2)==5000, 'returned grain releases bunker capacity')
end
do
    local p,s,spec=fixture(1000)
    local connection={player=g_localPlayer,events=0}
    function connection:getIsServer() return false end
    function connection:sendEvent(event) self.events=self.events+1; self.lastEvent=event end
    DieselBarrelEvent.newRequest(p):run(connection)
    check(spec.spawner.requests==1, 'valid remote client can request a barrel')
    p:dieselProductionOnBarrelSpawned(nil,PalletSpawner.RESULT_NO_SPACE,1)
    check(connection.events==1 and connection.lastEvent.messageKey=='dieselProduction_spawnBlocked',
        'result is returned only to the requesting connection')
    DieselBarrelEvent.newResult(p,'fake_result'):run(connection)
    check(spec.spawner.requests==1, 'server must reject client-forged result messages')
end
return tests
