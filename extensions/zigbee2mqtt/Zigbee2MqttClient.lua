local logger = require('jls.lang.logger'):get(...)
local Promise = require('jls.lang.Promise')
local Exception = require('jls.lang.Exception')
local json = require('jls.util.json')
local tables = require('jls.util.tables')
local Url = require('jls.net.Url')
local mqtt = require('jls.net.mqtt')

local Thing = require('lha.Thing')
local utils = require('lha.utils')

return require('jls.lang.class').create(function(zigbee2mqtt)

  function zigbee2mqtt:initialize(url, baseTopic, mapping)
    self.url = url or 'tcp://localhost:1883'
    self.baseTopic = baseTopic or 'zigbee2mqtt'
    self.mapping = utils.replaceRefs(mapping or {}, {
      Thing = Thing,
      utils = utils,
      math = math,
    })
    self.topics = {}
    self.connected = false
  end

  function zigbee2mqtt:updateConnectedState(value)
    logger:fine('updateConnectedState(%s)', value)
  end

  function zigbee2mqtt:publishEvent(name, ...)
    logger:finest('publishEvent(%s, ...)', name)
    if self.eventHandler then
      self.eventHandler(name, ...)
    end
  end

  function zigbee2mqtt:setEventHandler(eventHandler)
    self.eventHandler = eventHandler
  end

  -- Zigbee2MQTT topics, see https://www.zigbee2mqtt.io/guide/usage/mqtt_topics_and_messages.html
  --   <base>/bridge/devices       the list of paired devices
  --   <base>/bridge/state         the bridge state, online or offline
  --   <base>/<friendly_name>      the device state as a JSON object
  --   <base>/<friendly_name>/set  the device state to set as a JSON object
  --   <base>/<friendly_name>/get  a request to get the device state
  --   <base>/<friendly_name>/availability the device availability as a JSON object
  function zigbee2mqtt:setDevices(devices)
    local topics = {}
    for _, device in ipairs(devices) do
      local friendlyName = device.friendly_name
      if friendlyName then
        -- a friendly name may contain a slash, so topics are matched by name
        topics[friendlyName] = true
      end
    end
    self.topics = topics
    self:publishEvent('devices', devices)
  end

  --[[
  The access property is a 3-bit bitmask.
    Bit 1: The property can be found in the published state of this device.
    Bit 2: The property can be set with a /set command
    Bit 3: The property can be retrieved with a /get command (when this bit is true, bit 1 will also be true)
  ]]

  function zigbee2mqtt:onMessage(topicName, payload)
    local prefix = self.baseTopic..'/'
    if string.sub(topicName, 1, #prefix) ~= prefix then
      return
    end
    local relative = string.sub(topicName, #prefix + 1)
    if relative == 'bridge/definitions' or relative == 'bridge/groups' then
      return
    end
    logger:finest('onMessage(%s, %s)', topicName, payload)
    logger:info('onMessage(%s, #%l)', topicName, payload)
    if #payload == 0 then
      return
    end
    local status, message = Exception.pcall(json.decode, payload)
    if not status then
      logger:warn('Invalid JSON message, %s', message)
      return
    end
    if type(message) ~= 'table' then
      logger:warn('Invalid JSON value, %s', type(message))
      return
    end
    if relative == 'bridge/devices' then
      self:setDevices(message)
    elseif relative == 'bridge/state' then
      self:publishEvent('bridgeState', message)
    elseif relative == 'bridge/event' then
      self:publishEvent('bridgeEvent', message)
    elseif relative == 'bridge/logging' then
      logger:finer('%s [%s] %s', message.namespace, message.level, message.message)
    else
      local entry = self.topics[relative]
      if entry then
        self:publishEvent('state', relative, message)
      else
        local friendlyName = string.match(relative, '^(.*)/availability$')
        if friendlyName then
          self:publishEvent('availability', friendlyName, message)
        end
      end
    end
  end

  function zigbee2mqtt:connect()
    if self.connecting then
      return Promise.resolve()
    end
    self:close()
    self.connecting = true
    local tUrl = Url.parse(self.url)
    local mqttClient = mqtt.MqttClient:new()
    local z2m = self
    self.mqttClient = mqttClient
    function mqttClient:onMessage(topicName, payload)
      z2m:onMessage(topicName, payload)
    end
    function mqttClient:onError(reason)
      z2m.connected = false
      z2m.connecting = false
      z2m:updateConnectedState(false)
      logger:warn('MQTT error "%s"', reason)
    end
    return mqttClient:connect(tUrl.host, tUrl.port):next(function()
      logger:info('MQTT connected on "%s"', self.url)
      self.connected = true
      self.connecting = false
      self:updateConnectedState(true)
      return mqttClient:subscribe(self.baseTopic..'/#')
    end, function(reason)
      self.connected = false
      self.connecting = false
      self:updateConnectedState(false)
      logger:warn('Cannot connect to MQTT on "%s" due to %s', self.url, reason)
      return Promise.reject(reason)
    end)
  end

  function zigbee2mqtt:close()
    local mqttClient = self.mqttClient
    self.mqttClient = nil
    self.connected = false
    self.connecting = false
    if mqttClient then
      Exception.pcall(function()
        mqttClient:close()
      end)
    end
  end

  function zigbee2mqtt:refresh()
    if not self.connected and not self.connecting then
      logger:info('Reconnecting')
      self:connect():catch(function(reason)
        logger:warn('Reconnect failed due to %s', reason)
      end)
    end
  end

  function zigbee2mqtt:publish(topic, payload, options)
    if not self.mqttClient or not self.connected then
      return Promise.reject('not connected')
    end
    return self.mqttClient:publish(self.baseTopic..'/'..topic, payload, options or {qos = 0})
  end

  function zigbee2mqtt:requestState(friendlyName, mappingDevice)
    local payload = {}
    for _, info in ipairs(mappingDevice and mappingDevice.properties or {}) do
      if info.key and info.get then
        payload[info.key] = ''
      end
    end
    if next(payload) == nil then
      return Promise.resolve()
    end
    return self:publish(friendlyName..'/get', json.encode(payload))
  end

  function zigbee2mqtt:findDeviceFromDevice(device)
    local definition = device.definition or {}
    for _, mappingDevice in ipairs(self.mapping.devices or {}) do
      if definition.model == mappingDevice.model and (not mappingDevice.vendor or definition.vendor == mappingDevice.vendor) then
        return mappingDevice
      end
    end
  end

  function zigbee2mqtt:createThingFromDevice(device, mappingDevice)
    local title = utils.expand(self.mapping.title, device)
    if not title or title == '' then
      title = device.friendly_name
    end
    local description = utils.expand(self.mapping.description, device)
    local thing = Thing:new(title, description)
    if mappingDevice.capabilities then
      for _, capability in ipairs(mappingDevice.capabilities) do
        thing:addType(capability)
      end
    end
    for _, info in ipairs(mappingDevice.properties or {}) do
      utils.addThingPropertyFromInfo(thing, info.name, info, device)
    end
    if next(thing:getProperties()) then
      return thing
    end
  end

  function zigbee2mqtt:updateThing(thing, mappingDevice, data)
    for _, info in ipairs(mappingDevice.properties or {}) do
      local value
      if info.value ~= nil then
        value = utils.expand(info.value, data)
      elseif info.key then
        value = tables.getPath(data, info.key)
      else
        value = tables.getPath(data, info.name)
      end
      if utils.isValue(value) then
        if info.adapter then
          value = info.adapter(value)
        end
        if utils.isValue(value) then
          thing:updatePropertyValue(info.name, value)
        end
      end
    end
  end

  function zigbee2mqtt:setThingValue(friendlyName, mappingDevice, name, value)
    for _, info in ipairs(mappingDevice.properties or {}) do
      if name == info.name then
        if info.readOnly or (info.metadata and info.metadata.readOnly) then
          return Promise.reject(string.format('The property "%s" is read only', name))
        end
        local setValue = value
        if info.setAdapter then
          setValue = info.setAdapter(value)
        end
        local key = info.setKey or info.key or info.name
        local payload = {}
        payload[key] = setValue
        return self:publish(friendlyName..'/set', json.encode(payload))
      end
    end
    return Promise.reject(string.format('No property for name "%s"', name))
  end

end)
