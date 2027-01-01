-- What an app of a profile may see and use of the console's sound graph (ADR-074 point 2).
--
-- An app is a client that its profile's sound server marked "ruya-profile" (or "flatpak", which the server sets when it
-- can read the sandbox). It has no rights but the ones below, and its playback goes to the lasting sink of its own
-- server, whatever target it names. "Its own server" is told by pipewire.sec.pid, which PipeWire takes from the socket.
-- Every profile's lasting sink has the same name, so a recording that names it also gets the one of its own server.

cutils = require ("common-utils")
lutils = require ("linking-utils")
log = Log.open_topic ("s-ruya-profile-sound")

LASTING_SINK = "ruya-game-sound"

clients_om = ObjectManager { Interest { type = "client" } }

function isApp (client)
  local access = cutils.get_client_access (client.properties)
  return access == "ruya-profile" or access == "flatpak"
end

-- Whether an app made the node, and the client that did. A node without a client is PipeWire's own (ruya-silence). A
-- client that is not known is taken for an app: nobody can vouch for its node.
function madeByApp (node)
  local id = node:get_property ("client.id")
  if id == nil then
    return false, nil
  end
  local owner = clients_om:lookup { Constraint { "bound-id", "=", tonumber (id), type = "gobject" } }
  return owner == nil or isApp (owner), owner
end

-- An app can give a stream any name, so a node an app made is never the lasting sink.
function isLastingSinkOf (node, client)
  local by_app, owner = madeByApp (node)
  local pid = client:get_property ("pipewire.sec.pid")
  return node:get_property ("node.name") == LASTING_SINK and
      node:get_property ("media.class") == "Audio/Sink" and
      not by_app and owner ~= nil and pid ~= nil and
      owner:get_property ("pipewire.sec.pid") == pid
end

app_pm = PermissionManager ()
app_pm:set_default_permissions (Perm.NONE)
app_pm:set_core_permissions (Perm.RX)
for _, kind in ipairs { "factory", "link", "metadata" } do
  app_pm:add_interest_match_simple (Perm.R, Interest { type = kind })
end
-- WirePlumber has no type for a module.
app_pm:add_interest_match_simple (Perm.R, Interest {
  type = "globalProxy", Constraint { "module.name", "+", type = "pw-global" }
})
app_pm:add_interest_match (function (_, client, object)
  return object ["bound-id"] == client ["bound-id"] and Perm.ALL or Perm.NONE
end, Interest { type = "client" })
app_pm:add_interest_match (function (_, client, node)
  if tonumber (node:get_property ("client.id")) == client ["bound-id"] then
    return Perm.ALL
  elseif isLastingSinkOf (node, client) then
    return Perm.RX
  elseif node:get_property ("media.class") == "Audio/Source" then
    return not madeByApp (node) and Perm.RX or Perm.NONE
  end
  return Perm.NONE
end, Interest { type = "node" })

SimpleEventHook {
  name = "client/find-ruya-profile-access",
  before = { "client/find-config-access", "client/find-flatpak-access", "client/find-default-access" },
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-access" },
    },
  },
  execute = function (event)
    local client = event:get_subject ()
    if isApp (client) then
      event:set_data ("effective-access", "ruya-profile")
      event:set_data ("permission-manager", app_pm)
    end
  end
}:register ()

-- An app adds only playback and recording streams. PipeWire passes any class it names on, and WirePlumber would take a
-- sink or a source of an app for one of the console's: with a high priority for the default, or by a real one's name.
STREAMS = { ["Stream/Output/Audio"] = true, ["Stream/Input/Audio"] = true }

function isStream (node)
  return STREAMS [node:get_property ("media.class")] == true and
      STREAMS [node ["global-properties"] ["media.class"]] == true
end

SimpleEventHook {
  name = "node/refuse-ruya-profile-device",
  before = "node/create-item",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "node-added" },
    },
  },
  execute = function (event)
    local node = event:get_subject ()
    if not madeByApp (node) then
      return
    end
    if not isStream (node) then
      log:warning (node, "an app's node is no stream, destroyed: " .. tostring (node:get_property ("media.class")))
      node:request_destroy ()
      event:stop_processing ()
      return
    end
    -- The class of a stream can change later.
    node:connect ("notify::properties", function (n)
      if not isStream (n) then
        log:warning (n, "an app's stream changed its class, destroyed: " .. tostring (n:get_property ("media.class")))
        n:request_destroy ()
      end
    end)
  end
}:register ()

SimpleEventHook {
  name = "linking/find-ruya-profile-target",
  before = { "linking/find-media-role-target", "linking/find-defined-target", "linking/find-audio-group-target",
             "linking/find-filter-target", "linking/find-default-target", "linking/find-best-target",
             "linking/get-filter-from-target", "linking/prepare-link" },
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-target" },
    },
  },
  execute = function (event)
    local _, om, si, si_props, si_flags = lutils:unwrap_select_target_event (event)
    local by_app, client = madeByApp (si:get_associated_proxy ("node"))
    if not by_app then
      return
    end
    if si_props ["item.node.direction"] ~= "output" and si_props ["target.object"] ~= LASTING_SINK then
      return
    end
    for target in om:iterate { type = "SiLinkable", Constraint { "node.name", "=", LASTING_SINK } } do
      if client ~= nil and isLastingSinkOf (target:get_associated_proxy ("node"), client) then
        si_flags.has_defined_target = true
        si_flags.can_passthrough = false
        event:set_data ("target", target)
        return
      end
    end
    log:warning (si, "the profile's lasting sink is not there: the stream is not linked")
    event:stop_processing ()
  end
}:register ()

-- An app's stream is a target for nobody but the client that made it. WirePlumber also finds a stream as a target: by its
-- name (node.name, object.path) or by a role (device.intended-roles), and an app can give its stream any. Whoever asked
-- gets the real device of that name, else what the later hooks find, else, with node.dont-fallback, nothing yet.
SimpleEventHook {
  name = "linking/refuse-ruya-profile-stream",
  after = { "linking/find-defined-target", "linking/find-audio-group-target", "linking/find-filter-target",
            "linking/find-media-role-target", "linking/find-media-role-sink-target" },
  before = { "linking/find-default-target", "linking/find-best-target", "linking/get-filter-from-target",
             "linking/prepare-link" },
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-target" },
    },
  },
  execute = function (event)
    local _, om, si, si_props, si_flags, target = lutils:unwrap_select_target_event (event)
    if target == nil then
      return
    end
    local by_app, maker = madeByApp (target:get_associated_proxy ("node"))
    local _, asker = madeByApp (si:get_associated_proxy ("node"))
    if not by_app or (maker ~= nil and asker ~= nil and maker ["bound-id"] == asker ["bound-id"]) then
      return
    end
    log:info (si, "an app's stream is no target")
    local device = nil
    for other in om:iterate { type = "SiLinkable", Constraint { "node.name", "=", target.properties ["node.name"] } } do
      if other.properties ["item.node.direction"] == target.properties ["item.node.direction"] and
          not madeByApp (other:get_associated_proxy ("node")) and lutils.canLink (si_props, other) then
        device = other
        break
      end
    end
    si_flags.has_defined_target = device ~= nil
    si_flags.can_passthrough = false
    event:set_data ("target", device)
    if device == nil and cutils.parseBool (si_props ["node.dont-fallback"]) then
      log:info (si, "... waiting for the device")
      event:stop_processing ()
    end
  end
}:register ()

-- Ready only when both know the graph: the first app must not be judged on half of it.
Script.async_activation = true
clients_om:connect ("installed", function ()
  app_pm:activate (Features.ALL, function (_, e)
    if e then
      Script:finish_activation_with_error ("the apps' permission manager: " .. tostring (e))
    else
      Script:finish_activation ()
    end
  end)
end)
clients_om:activate ()
