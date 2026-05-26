#!/usr/bin/env bash
TRIGGER_PORT="${TRIGGER_PORT:-3001}"
curl -s -X POST "http://127.0.0.1:${TRIGGER_PORT}/trigger" \
  -H "Content-Type: application/json" \
  -d '{"prompt": "SYSTEM: morning_ignition"}' > /dev/null 2>&1
