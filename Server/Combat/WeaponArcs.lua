-- BFV hull-relative angles in radians. Keep the mapping used for target selection
-- and the final input in one place. The runtime has no per-seat limit query.
local WeaponArcs = {}
local PI, TWO_PI = math.pi, math.pi * 2
local cache = {}

function WeaponArcs.Kind(typeName)
    local key = typeName or ""
    if cache[key] then
        return cache[key]
    end
    local name = key:lower():gsub("[%s_%-]", "")
    local kind = "unknown"
    if name:find("type10%f[%D]") or name:find("coastal") then
        kind = "heavyAA"
    elseif name:find("pak40") or name:find("6pounder") or name:find("6pdr") or name:find("sixpounder") then
        kind = "AT"
    elseif key:lower():find("_aa_") or name:find("stationaryaa") or name:find("towableaa")
        or name:find("bofors") or name:find("flak") or name:find("valentineaa")
        or name:find("wirbelwind") or name:find("ostwind") then
        kind = "AA"
    elseif key:lower():find("_mg_") or name:find("stationarymg") or name:find("towablemg") or name:find("mg34")
        or name:find("vickers") or name:find("browning") or name:find("type93") or name:find("hmg") then
        kind = "MG"
    end
    cache[key] = kind
    return kind
end

function WeaponArcs.Limits(typeName, fixedMount)
    if not fixedMount then
        return PI, -1.2, 1.2
    end
    local kind = WeaponArcs.Kind(typeName)
    if kind == "AA" or kind == "heavyAA" then
        return PI, -0.18, 1.25
    elseif kind == "MG" then
        return 0.90, -0.32, 0.45
    end
    -- Unknown posts use the narrowest known ground mount (Pak 40 / six-pounder).
    return 0.35, -0.18, 0.28
end

local function finite(value)
    return type(value) == "number" and math.abs(value) < math.huge
end

local function wrapPi(yaw)
    return (yaw + PI) % TWO_PI - PI
end

function WeaponArcs.Clamp(yaw, pitch, maxYaw, minPitch, maxPitch)
    local signed = finite(yaw) and wrapPi(yaw) or 0
    return math.clamp(signed, -maxYaw, maxYaw), math.clamp(finite(pitch) and pitch or 0, minPitch, maxPitch)
end

-- Only a full traverse accepts the unsigned camera convention [0, 2*pi).
function WeaponArcs.EngineYaw(signedYaw, maxYaw)
    return maxYaw >= PI and signedYaw < 0 and signedYaw + TWO_PI or signedYaw
end

function WeaponArcs.IsLegal(yaw, pitch, maxYaw, minPitch, maxPitch)
    return finite(yaw) and finite(pitch) and math.abs(wrapPi(yaw)) <= maxYaw + 1e-7
        and pitch >= minPitch and pitch <= maxPitch
end

function WeaponArcs.Reset()
    cache = {}
end

return WeaponArcs
