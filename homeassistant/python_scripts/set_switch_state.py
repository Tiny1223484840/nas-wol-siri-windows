entity_id = data.get("entity_id")
state = data.get("state")
if entity_id and state in ("on", "off"):
    cur = hass.states.get(entity_id)
    if cur is not None:
        hass.states.set(entity_id, state, cur.attributes.copy())
