## Overview

This extension exposes Zigbee devices through [Zigbee2MQTT](https://www.zigbee2mqtt.io/).

## Prerequisites

Zigbee2MQTT must be available along with an MQTT broker.

It is recommended to use Docker to run the [Zigbee2MQTT](https://www.zigbee2mqtt.io/guide/installation/) server.

### Docker

Follow the [Zigbee2MQTT Docker](https://www.zigbee2mqtt.io/guide/installation/02_docker.html) guide.

```sh
mkdir $HOME/zigbee2mqtt-data
docker run -d --name zigbee2mqtt --restart unless-stopped \
-p 8080:8080 -e TZ=Europe/Paris \
--device=/dev/serial/by-id/usb-0000_0000-if00:/dev/ttyACM0 \
-v $HOME/zigbee2mqtt-data:/app/data \
-v /run/udev:/run/udev:ro \
koenkk/zigbee2mqtt:latest
```

An MQTT broker such as [Mosquitto](https://mosquitto.org/) is also required, the MQTT broker extension could be used.

## Setup

Provide the MQTT broker URL, default to `tcp://localhost:1883`, and the Zigbee2MQTT base topic, default to `zigbee2mqtt`.

## Usage

You need to pair your devices with Zigbee2MQTT prior adding them through this extension.

The devices are discovered from the `<baseTopic>/bridge/devices` topic and their state is read from the `<baseTopic>/<friendly_name>` topic.
Setting a property publishes the new value on the `<baseTopic>/<friendly_name>/set` topic.

Devices are mapped using their Zigbee2MQTT model and vendor from the `mapping.json` file.
Adding or modifying a supported device only requires editing `mapping.json`.

A device entry defines the model, optional vendor, capabilities and properties:

```json
{
  "model": "WSDCGQ11LM",
  "vendor": "Aqara",
  "capabilities": ["TemperatureSensor", "HumiditySensor", "BarometricPressureSensor"],
  "properties": [
    "$ref:/property/batterySensor",
    "$ref:/property/temperature",
    "$ref:/property/humidity",
    "$ref:/property/pressure"
  ]
}
```

A property defines the state key to read, the thing property name to update, the optional metadata and adapters:

```json
{
  "key": "state",
  "name": "on",
  "metadata": "$ref:/metadata/on",
  "get": true,
  "adapter": "$lua:return value == 'ON'",
  "setAdapter": "$lua:return value and 'ON' or 'OFF'"
}
```

The `adapter` converts the Zigbee2MQTT value to the thing value and the `setAdapter` converts the thing value back to the Zigbee2MQTT value.
The `setKey` property allows to publish on a different key than the one used for reading.
The `get` property indicates whether the value can be requested from the device.

