-- Opt-in controller for the wood distributor's decorative log stacks.
-- Storage invokes setState for every changed fill type, including WOOD_INPUT.
-- Quantize visual height and coalesce updates; never alter storage or production.
WoodStorageFillPlane = {}
local WoodStorageFillPlane_mt = Class(WoodStorageFillPlane, FillPlane)

WoodStorageFillPlane.UPDATE_INTERVAL = 1000 -- real milliseconds, independent of game time scale
WoodStorageFillPlane.HEIGHT_STEPS = 200 -- 2.88 m / 200 = 1.44 cm

function WoodStorageFillPlane.new(customMt)
    local self = FillPlane.new(customMt or WoodStorageFillPlane_mt)
    self.pendingState = nil
    self.appliedState = nil
    self.nextUpdateTime = 0
    self.updateMission = nil
    self.deleted = false
    return self
end

function WoodStorageFillPlane:stopUpdating()
    if self.updateMission ~= nil then
        self.updateMission:removeUpdateable(self)
        self.updateMission = nil
    end
end

function WoodStorageFillPlane:applyState(state)
    self.pendingState = nil
    self:stopUpdating()
    if self.appliedState == state then
        return false
    end
    self.appliedState = state
    self.nextUpdateTime = g_time + self.UPDATE_INTERVAL
    return FillPlane.setState(self, state)
end

function WoodStorageFillPlane:setState(state)
    if self.deleted or not self.loaded then
        return false
    end
    state = math.clamp(state, 0, 1)
    state = math.floor(state * self.HEIGHT_STEPS + 0.5) / self.HEIGHT_STEPS
    if state == self.appliedState then
        self.pendingState = nil
        self:stopUpdating()
        return false
    end
    -- Initial/restored fill levels and empty/full endpoints must apply immediately.
    if self.appliedState == nil or state == 0 or state == 1 or g_time >= self.nextUpdateTime then
        return self:applyState(state)
    end
    self.pendingState = state
    if self.updateMission == nil then
        self.updateMission = g_currentMission
        self.updateMission:addUpdateable(self)
    end
    return false
end

function WoodStorageFillPlane:update(dt)
    if not self.deleted and self.pendingState ~= nil and g_time >= self.nextUpdateTime then
        self:applyState(self.pendingState)
    end
end

function WoodStorageFillPlane:delete()
    self.deleted = true
    self.pendingState = nil
    self:stopUpdating()
    FillPlane.delete(self)
end
