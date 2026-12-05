local extension = ...

local logger = extension:getLogger()
local File = require('jls.io.File')
local json = require('jls.util.json')

local utils = require('lha.utils')

local Zigbee2Mqtt = extension:require('Zigbee2MqttClient')

local thingsMap = {}
local deviceMap = {}
local friendlyNameMap = {}
local availabilityMap = {}
local zigbee2mqtt

local function updateThingProperties(thing, device, mappingDevice)
  for _, info in ipairs(mappingDevice.properties or {}) do
    if not thing:hasProperty(info.name) then
      utils.addThingPropertyFromInfo(thing, info.name, info, device)
    end
  end
end

local function onDevice(device)
  local definition = device.definition
  local friendlyName = device.friendly_name
  local id = device.ieee_address
  if device.type ~= 'Coordinator' and definition and friendlyName and id then
    friendlyNameMap[friendlyName] = id
    local mappingDevice = zigbee2mqtt:findDeviceFromDevice(device)
    if mappingDevice then
      local thing = thingsMap[id]
      if thing == nil then
        thing = zigbee2mqtt:createThingFromDevice(device, mappingDevice)
        if thing then
          logger:info('New thing found %s with id %s', thing, id)
          extension:discoverThing(id, thing)
        else
          thing = false
        end
        thingsMap[id] = thing
      else
        updateThingProperties(thing, device, mappingDevice)
        if extension:getDiscoveredThingByKey(id) then
          extension:removeDiscoveredThingByKey(id)
        end
      end
      if thing then
        deviceMap[id] = {
          device = device,
          mapping = mappingDevice,
          friendlyName = friendlyName
        }
        local available = availabilityMap[friendlyName]
        if available ~= nil and thing:hasProperty('reachable') then
          thing:updatePropertyValue('reachable', available)
        end
      end
    end
  end
end

local function onDevices(devices)
  for _, device in ipairs(devices) do
    onDevice(device)
  end
  if zigbee2mqtt and zigbee2mqtt.connected then
    for _, entry in pairs(deviceMap) do
      zigbee2mqtt:requestState(entry.friendlyName, entry.mapping)
    end
  end
end

local function onState(friendlyName, data)
  local id = friendlyNameMap[friendlyName]
  local thing = id and thingsMap[id]
  local entry = id and deviceMap[id]
  if thing and entry then
    zigbee2mqtt:updateThing(thing, entry.mapping, data)
  end
end

local function onAvailability(friendlyName, data)
  local available = data.state == 'online'
  availabilityMap[friendlyName] = available
  local id = friendlyNameMap[friendlyName]
  local thing = id and thingsMap[id]
  if thing and thing:hasProperty('reachable') then
    thing:updatePropertyValue('reachable', available)
  end
end

local function onBridgeState(state)
  logger:info('Bridge state is "%s"', state)
end

local function onEvent(name, ...)
  if name == 'devices' then
    onDevices(...)
  elseif name == 'state' then
    onState(...)
  elseif name == 'availability' then
    onAvailability(...)
  elseif name == 'bridgeState' then
    onBridgeState(...)
  elseif name == 'bridgeEvent' then
    logger:fine('Bridge event %T', ...)
  end
end

local function setThingPropertyValue(thing, name, value)
  local id = utils.findKey(thingsMap, thing)
  local entry = id and deviceMap[id]
  if entry then
    zigbee2mqtt:setThingValue(entry.friendlyName, entry.mapping, name, value):next(function()
      thing:updatePropertyValue(name, value)
    end, function(reason)
      logger:warn('Fail to set thing %s (id: %s) property "%s" to value "%s" due to "%s"', thing, id, name, value, reason)
    end)
  else
    logger:warn('Fail to set thing %s property "%s" due to unknown device', thing, name)
  end
end

extension:subscribeEvent('things', function()
  logger:info('Looking for things')
  thingsMap = extension:getThingsByDiscoveryKey()
  for id, thing in pairs(thingsMap) do
    thing.setPropertyValue = setThingPropertyValue
    local entry = deviceMap[id]
    if entry then
      updateThingProperties(thing, entry.device, entry.mapping)
    end
    if extension:getDiscoveredThingByKey(id) then
      extension:removeDiscoveredThingByKey(id)
    end
  end
end)

extension:subscribeEvent('poll', function()
  logger:info('Polling')
  if zigbee2mqtt and zigbee2mqtt.connected then
    for _, entry in pairs(deviceMap) do
      zigbee2mqtt:requestState(entry.friendlyName, entry.mapping)
    end
  end
end)

extension:subscribeEvent('heartbeat', function()
  if zigbee2mqtt then
    zigbee2mqtt:refresh()
  end
end)

extension:subscribeEvent('startup', function()
  logger:info('Starting')
  if zigbee2mqtt then
    zigbee2mqtt:close()
  end
  local config = extension:getConfiguration()
  local mappingFile = File:new(extension.dir, 'mapping.json')
  local mapping = json.decode(mappingFile:readAll())
  zigbee2mqtt = Zigbee2Mqtt:new(config.url, config.baseTopic, mapping)
  zigbee2mqtt:setEventHandler(onEvent)
  zigbee2mqtt:connect():next(function()
    logger:info('Connected')
  end, function(reason)
    logger:warn('Connection failed: %s', reason)
  end)
end)

extension:subscribeEvent('shutdown', function()
  logger:info('shutdown')
  if zigbee2mqtt then
    zigbee2mqtt:close()
  end
end)
