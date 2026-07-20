# ADR 0001: Model-aware Stream Controller support

Status: Accepted

Date: 2026-07-18

## Context

RazerStream originally supported the Razer Stream Controller, USB PID 0x0D06.
The Razer Stream Controller X uses PID 0x0D09 and the same serial,
WebSocket, command, brightness, and framebuffer protocol family, but has a
different physical layout: fifteen 96x96 keys in a 5x3 grid on a 480x288
display. It has no knobs, separate button LEDs, haptics, touchscreen, or
touch gestures.

The reverse engineered reference is foxxyz/loupedeck, especially its
device.js geometry and constants.js X key mapping. RazerStream reimplements
only the documented behavior; it does not depend on the JavaScript package.

## Decision

RazerStreamKit owns a DeviceModel descriptor with identity, geometry, and
capabilities. Discovery returns the model together with the serial path;
RazerStreamDevice uses that model for input parsing, framebuffer coordinates,
and command capability checks.

Profiles are model-specific. Existing profiles without a model decode as the
original controller. The app stores the last active profile for each model and
selects it on connection, creating a blank matching profile when needed. It
does not automatically convert layouts between twelve and fifteen keys.

The app shares tile actions and behavior modes across models. It renders a
5x3 key mirror for the X and omits controls unavailable on that hardware.

## Consequences

The transport and action engine remain shared. Rendering and profiles become
geometry-aware, and unsupported haptic or LED commands fail explicitly.
Only one controller is actively driven at a time. Simultaneous multi-device
operation and cross-model profile conversion are out of scope.

## References

- https://github.com/foxxyz/loupedeck/blob/master/device.js
- https://github.com/foxxyz/loupedeck/blob/master/constants.js
