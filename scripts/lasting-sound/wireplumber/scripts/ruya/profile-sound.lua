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

-- The client that made the object, nil when the console's PipeWire did.
function ownerOf (object)
  local id = object:get_property ("client.id")
  return id and clients_om:lookup { Constraint { "bound-id", "=", tonumber (id), type = "gobject" } }
end

-- An app can give a stream any name and class, so a node an app made is never the lasting sink.
function isLastingSinkOf (node, client)
  local owner = ownerOf (node)
  local pid = client:get_property ("pipewire.sec.pid")
  return node:get_property ("node.name") == LASTING_SINK and
      node:get_property ("media.class") == "Audio/Sink" and
      owner ~= nil and pid ~= nil and not isApp (owner) and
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
    local owner = ownerOf (node)
    return (owner == nil or not isApp (owner)) and Perm.RX or Perm.NONE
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
    local client = ownerOf (si:get_associated_proxy ("node"))
    if client == nil or not isApp (client) then
      return
    end
    if si_props ["item.node.direction"] ~= "output" and si_props ["target.object"] ~= LASTING_SINK then
      return
    end
    for target in om:iterate { type = "SiLinkable", Constraint { "node.name", "=", LASTING_SINK } } do
      if isLastingSinkOf (target:get_associated_proxy ("node"), client) then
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
