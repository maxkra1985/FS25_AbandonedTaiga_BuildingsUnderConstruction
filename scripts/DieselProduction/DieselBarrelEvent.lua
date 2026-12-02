-- Client requests contain only the placeable. Capacity, ownership, position,
-- construction status, and available fuel are resolved again by the server.
DieselBarrelEvent = {}
local DieselBarrelEvent_mt = Class(DieselBarrelEvent, Event)
InitEventClass(DieselBarrelEvent, "DieselBarrelEvent")

function DieselBarrelEvent.emptyNew()
    return Event.new(DieselBarrelEvent_mt)
end
function DieselBarrelEvent.newRequest(placeable)
    local self = DieselBarrelEvent.emptyNew()
    self.placeable = placeable
    return self
end
function DieselBarrelEvent.newResult(placeable, messageKey)
    local self = DieselBarrelEvent.newRequest(placeable)
    self.messageKey = messageKey
    return self
end
function DieselBarrelEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.placeable)
    streamWriteBool(streamId, self.messageKey ~= nil)
    if self.messageKey ~= nil then streamWriteString(streamId, self.messageKey) end
end
function DieselBarrelEvent:readStream(streamId, connection)
    self.placeable = NetworkUtil.readNodeObject(streamId)
    if streamReadBool(streamId) then self.messageKey = streamReadString(streamId) end
    self:run(connection)
end
function DieselBarrelEvent:run(connection)
    if connection:getIsServer() then
        if self.messageKey ~= nil then DieselBarrelEvent.showResult(self.placeable, self.messageKey) end
    elseif self.messageKey == nil and self.placeable ~= nil
        and self.placeable.dieselProductionRequestBarrel ~= nil then
        self.placeable:dieselProductionRequestBarrel(connection)
    end
end
function DieselBarrelEvent.showResult(placeable, key)
    if g_localPlayer == nil then return end
    local environment = placeable ~= nil and placeable.customEnvironment or g_currentModName
    local message = g_i18n:getText(key, environment)
    g_currentMission:showBlinkingWarning(message, 4000)
end
