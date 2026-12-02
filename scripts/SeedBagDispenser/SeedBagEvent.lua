-- Client requests contain only the placeable. Capacity, ownership, position,
-- construction status, and available seeds are resolved again by the server.
SeedBagEvent = {}
local SeedBagEvent_mt = Class(SeedBagEvent, Event)
InitEventClass(SeedBagEvent, "SeedBagEvent")

function SeedBagEvent.emptyNew()
    return Event.new(SeedBagEvent_mt)
end
function SeedBagEvent.newRequest(placeable)
    local self = SeedBagEvent.emptyNew()
    self.placeable = placeable
    return self
end
function SeedBagEvent.newResult(placeable, messageKey)
    local self = SeedBagEvent.newRequest(placeable)
    self.messageKey = messageKey
    return self
end
function SeedBagEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.placeable)
    streamWriteBool(streamId, self.messageKey ~= nil)
    if self.messageKey ~= nil then streamWriteString(streamId, self.messageKey) end
end
function SeedBagEvent:readStream(streamId, connection)
    self.placeable = NetworkUtil.readNodeObject(streamId)
    if streamReadBool(streamId) then self.messageKey = streamReadString(streamId) end
    self:run(connection)
end
function SeedBagEvent:run(connection)
    if connection:getIsServer() then
        if self.messageKey ~= nil then SeedBagEvent.showResult(self.placeable, self.messageKey) end
    elseif self.messageKey == nil and self.placeable ~= nil
        and self.placeable.seedBagDispenserRequestBag ~= nil then
        self.placeable:seedBagDispenserRequestBag(connection)
    end
end
function SeedBagEvent.showResult(placeable, key)
    if g_localPlayer == nil then return end
    local environment = placeable ~= nil and placeable.customEnvironment or g_currentModName
    local message = g_i18n:getText(key, environment)
    g_currentMission:showBlinkingWarning(message, 4000)
end
