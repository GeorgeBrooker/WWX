ContactDrawingTools = ContactDrawingTools or {}

ContactDrawingTools.ShapeRegistry = ContactDrawingTools.ShapeRegistry or {}

local shapeNextHandle = 1

local function copyPoint(point)
    return {x = point.x, y = point.y or 0, z = point.z}
end

local function newMarkId()
    if DrawingTools and DrawingTools.newMarkId then
        return DrawingTools.newMarkId()
    end

    local id = ContactDrawingTools.nextMarkId or 200000
    ContactDrawingTools.nextMarkId = id + 1
    return id
end

local lineSpacing = 10

local function lineMarkup(coalitionId, startPoint, endPoint, color)
    local id = newMarkId()
    trigger.action.lineToAll(coalitionId, id, copyPoint(startPoint), copyPoint(endPoint), color, 1, true, "")
    return {id = id}
end

local function moveLineMarkup(line, startPoint, endPoint)
    trigger.action.setMarkupPositionStart(line.id, copyPoint(startPoint))
    trigger.action.setMarkupPositionEnd(line.id, copyPoint(endPoint))
end

local function perpendicularOffset(startPoint, endPoint, distance)
    local dx = endPoint.x - startPoint.x
    local dz = endPoint.z - startPoint.z
    local length = math.sqrt((dx * dx) + (dz * dz))
    if length == 0 then
        return {x = 0, y = 0, z = 0}
    end

    return {
        x = -(dz / length) * distance,
        y = 0,
        z = (dx / length) * distance
    }
end

local function createSegmentLines(shape, name, startPoint, endPoint)
    local thickness = shape.lineWidth or 100
    local lineCount = math.max(1, math.floor(thickness / lineSpacing) + 1)
    local lines = {}

    for i = 1, lineCount do
        local distance = -thickness / 2 + (thickness * (i - 1) / (lineCount - 1))
        if lineCount == 1 then
            distance = 0
        end

        local offset = perpendicularOffset(startPoint, endPoint, distance)
        local offsetStart = {x = startPoint.x + offset.x, y = startPoint.y, z = startPoint.z + offset.z}
        local offsetEnd = {x = endPoint.x + offset.x, y = endPoint.y, z = endPoint.z + offset.z}
        lines[#lines + 1] = lineMarkup(shape.coalitionId, offsetStart, offsetEnd, shape.color)
    end

    shape.segments[name] = {id = lines[1].id, lines = lines}

    for i = 1, #lines do
        shape.lines[#shape.lines + 1] = lines[i]
    end
end

local function moveSegmentLines(shape, name, startPoint, endPoint)
    local segment = shape.segments[name]

    for i = 1, #segment.lines do
        local distance = 0
        if #segment.lines > 1 then
            local thickness = shape.lineWidth or 100
            distance = -thickness / 2 + (thickness * (i - 1) / (#segment.lines - 1))
        end

        local offset = perpendicularOffset(startPoint, endPoint, distance)
        local offsetStart = {x = startPoint.x + offset.x, y = startPoint.y, z = startPoint.z + offset.z}
        local offsetEnd = {x = endPoint.x + offset.x, y = endPoint.y, z = endPoint.z + offset.z}
        moveLineMarkup(segment.lines[i], offsetStart, offsetEnd)
    end
end

local function rebuildShapeLines(shape)
    for i = 1, #shape.lines do
        trigger.action.removeMark(shape.lines[i].id)
    end

    shape.lines = {}
    shape.segments = {}
    shape:createLines()
end

local Shape = {}
Shape.__index = Shape

function Shape:getId()
    return self.handle
end

function Shape:getLineIds()
    local ids = {}
    for i = 1, #self.lines do
        ids[i] = self.lines[i].id
    end
    return ids
end

function Shape:getSegmentId(name)
    local segment = self.segments[name]
    return segment and segment.id or nil
end

function Shape:destroy()
    if self.destroyed then
        return
    end

    for i = 1, #self.lines do
        trigger.action.removeMark(self.lines[i].id)
    end

    ContactDrawingTools.ShapeRegistry[self.handle] = nil
    self.destroyed = true
end

local function initializeShape(class, shapeType, coalitionId, center, legLength, lineWidth, color)
    local shape = setmetatable({}, class)
    shape.shapeType = shapeType
    shape.handle = shapeNextHandle
    shapeNextHandle = shapeNextHandle + 1
    shape.coalitionId = coalitionId or -1
    shape.center = copyPoint(center)
    shape.legLength = legLength
    shape.lineWidth = lineWidth
    shape.restoredLegLength = legLength
    shape.restoredLineWidth = lineWidth
    shape.color = color
    shape.lines = {}
    shape.segments = {}
    shape.destroyed = false

    ContactDrawingTools.ShapeRegistry[shape.handle] = shape
    return shape
end

function ContactDrawingTools.destroyAllShapes()
    for handle, shape in pairs(ContactDrawingTools.ShapeRegistry) do
        shape:destroy()
    end
end

function ContactDrawingTools.getShape(handle)
    return ContactDrawingTools.ShapeRegistry[handle]
end

-- ------------------------- TASWC shapes -------------------------
-- Exact line-segment counterparts to the TASWC markup polygons.
-- Each shape keeps and updates one persistent line markup per polygon side.

local TaswcSubsurfaceDiamond = {}
TaswcSubsurfaceDiamond.__index = TaswcSubsurfaceDiamond
setmetatable(TaswcSubsurfaceDiamond, {__index = Shape})

function TaswcSubsurfaceDiamond:new(coalitionId, center, legLength, lineWidth, color)
    legLength = legLength or 800
    lineWidth = lineWidth or 100
    color = color or {1, 1, 1, 1}
    local shape = initializeShape(TaswcSubsurfaceDiamond, "taswcSubsurfaceDiamond", coalitionId, center, legLength, lineWidth, color)
    shape:createLines()
    return shape
end

function TaswcSubsurfaceDiamond:getPoints()
    local p = self.center
    local l = self.legLength
    local w = self.lineWidth

    return {
        {x = p.x, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z},
        {x = p.x, y = p.y, z = p.z + l},
        {x = p.x, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z},
        {x = p.x, y = p.y, z = p.z - l - w}
    }
end

function TaswcSubsurfaceDiamond:getEndpoints()
    local points = self:getPoints()
    local endpoints = {}
    for i = 1, #points do
        endpoints["side" .. i] = {points[i], points[(i % #points) + 1]}
    end
    return endpoints
end

function TaswcSubsurfaceDiamond:createLines()
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        createSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSubsurfaceDiamond:move(newCenter)
    if self.destroyed then return end
    self.center = copyPoint(newCenter)
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        moveSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSubsurfaceDiamond:resize(legLength, lineWidth)
    local rebuild = lineWidth ~= nil and lineWidth ~= self.lineWidth
    self.legLength = legLength or self.legLength
    self.lineWidth = lineWidth or self.lineWidth
    if rebuild then
        rebuildShapeLines(self)
    else
        self:move(self.center)
    end
end


local TaswcSubsurfaceBox = {}
TaswcSubsurfaceBox.__index = TaswcSubsurfaceBox
setmetatable(TaswcSubsurfaceBox, {__index = Shape})

function TaswcSubsurfaceBox:new(coalitionId, center, legLength, lineWidth, color)
    legLength = legLength or 800
    lineWidth = lineWidth or 100
    color = color or {1, 1, 1, 1}
    local shape = initializeShape(TaswcSubsurfaceBox, "taswcSubsurfaceBox", coalitionId, center, legLength, lineWidth, color)
    shape:createLines()
    return shape
end

function TaswcSubsurfaceBox:getPoints()
    local p = self.center
    local l = self.legLength
    local w = self.lineWidth

    return {
        {x = p.x, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z + l},
        {x = p.x, y = p.y, z = p.z + l},
        {x = p.x, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z - l - w},
        {x = p.x, y = p.y, z = p.z - l - w}
    }
end

function TaswcSubsurfaceBox:getEndpoints()
    local points = self:getPoints()
    local endpoints = {}
    for i = 1, #points do
        endpoints["side" .. i] = {points[i], points[(i % #points) + 1]}
    end
    return endpoints
end

function TaswcSubsurfaceBox:createLines()
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        createSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSubsurfaceBox:move(newCenter)
    if self.destroyed then return end
    self.center = copyPoint(newCenter)
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        moveSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSubsurfaceBox:resize(legLength, lineWidth)
    local rebuild = lineWidth ~= nil and lineWidth ~= self.lineWidth
    self.legLength = legLength or self.legLength
    self.lineWidth = lineWidth or self.lineWidth
    if rebuild then
        rebuildShapeLines(self)
    else
        self:move(self.center)
    end
end


local TaswcSurfaceDiamond = {}
TaswcSurfaceDiamond.__index = TaswcSurfaceDiamond
setmetatable(TaswcSurfaceDiamond, {__index = Shape})

function TaswcSurfaceDiamond:new(coalitionId, center, legLength, lineWidth, color)
    legLength = legLength or 800
    lineWidth = lineWidth or 100
    color = color or {1, 1, 1, 1}
    local shape = initializeShape(TaswcSurfaceDiamond, "taswcSurfaceDiamond", coalitionId, center, legLength, lineWidth, color)
    shape:createLines()
    return shape
end

function TaswcSurfaceDiamond:getPoints()
    local p = self.center
    local l = self.legLength
    local w = self.lineWidth

    return {
        {x = p.x + l + w, y = p.y, z = p.z + 0.1},
        {x = p.x, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z},
        {x = p.x, y = p.y, z = p.z - l - w},
        {x = p.x + l + w, y = p.y, z = p.z - 0.1},
        {x = p.x + l, y = p.y, z = p.z - 0.1},
        {x = p.x, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z},
        {x = p.x, y = p.y, z = p.z + l},
        {x = p.x + l, y = p.y, z = p.z + 0.1}
    }
end

function TaswcSurfaceDiamond:getEndpoints()
    local points = self:getPoints()
    local endpoints = {}
    for i = 1, #points do
        endpoints["side" .. i] = {points[i], points[(i % #points) + 1]}
    end
    return endpoints
end

function TaswcSurfaceDiamond:createLines()
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        createSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSurfaceDiamond:move(newCenter)
    if self.destroyed then return end
    self.center = copyPoint(newCenter)
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        moveSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSurfaceDiamond:resize(legLength, lineWidth)
    local rebuild = lineWidth ~= nil and lineWidth ~= self.lineWidth
    self.legLength = legLength or self.legLength
    self.lineWidth = lineWidth or self.lineWidth
    if rebuild then
        rebuildShapeLines(self)
    else
        self:move(self.center)
    end
end


local TaswcSurfaceBox = {}
TaswcSurfaceBox.__index = TaswcSurfaceBox
setmetatable(TaswcSurfaceBox, {__index = Shape})

function TaswcSurfaceBox:new(coalitionId, center, legLength, lineWidth, color)
    legLength = legLength or 800
    lineWidth = lineWidth or 100
    color = color or {1, 1, 1, 1}
    local shape = initializeShape(TaswcSurfaceBox, "taswcSurfaceBox", coalitionId, center, legLength, lineWidth, color)
    shape:createLines()
    return shape
end

function TaswcSurfaceBox:getPoints()
    local p = self.center
    local l = self.legLength
    local w = self.lineWidth

    return {
        {x = p.x + l + w, y = p.y, z = p.z + 0.1},
        {x = p.x + l + w, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z + l + w},
        {x = p.x - l - w, y = p.y, z = p.z - l - w},
        {x = p.x + l + w, y = p.y, z = p.z - l - w},
        {x = p.x + l + w, y = p.y, z = p.z - 0.1},
        {x = p.x + l, y = p.y, z = p.z - 0.1},
        {x = p.x + l, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z - l},
        {x = p.x - l, y = p.y, z = p.z + l},
        {x = p.x + l, y = p.y, z = p.z + l},
        {x = p.x + l, y = p.y, z = p.z + 0.1}
    }
end

function TaswcSurfaceBox:getEndpoints()
    local points = self:getPoints()
    local endpoints = {}
    for i = 1, #points do
        endpoints["side" .. i] = {points[i], points[(i % #points) + 1]}
    end
    return endpoints
end

function TaswcSurfaceBox:createLines()
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        createSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSurfaceBox:move(newCenter)
    if self.destroyed then return end
    self.center = copyPoint(newCenter)
    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        moveSegmentLines(self, name, points[1], points[2])
    end
end

function TaswcSurfaceBox:resize(legLength, lineWidth)
    local rebuild = lineWidth ~= nil and lineWidth ~= self.lineWidth
    self.legLength = legLength or self.legLength
    self.lineWidth = lineWidth or self.lineWidth
    if rebuild then
        rebuildShapeLines(self)
    else
        self:move(self.center)
    end
end


function Shape:hide()
    self.hidden = true
    self.hiddenLegLength = self.legLength
    self.hiddenLineWidth = self.lineWidth

    local hiddenPoint = {x = -100000000, y = 0, z = -100000000}

    for i = 1, #self.lines do
        moveLineMarkup(self.lines[i], hiddenPoint, hiddenPoint)
    end
end

function Shape:show(newCenter)
    self.hidden = false
    self.center = copyPoint(newCenter)
    self.legLength = self.hiddenLegLength or self.restoredLegLength or self.legLength
    self.lineWidth = self.hiddenLineWidth or self.restoredLineWidth or self.lineWidth

    local endpoints = self:getEndpoints()
    for name, points in pairs(endpoints) do
        moveSegmentLines(self, name, points[1], points[2])
    end
end

function Shape:setColor(color)
    self.color = color
    for i = 1, #self.lines do
        trigger.action.setMarkupColor(self.lines[i].id, color)
    end
end


ContactDrawingTools.Shape = Shape
ContactDrawingTools.TaswcSubsurfaceDiamond = TaswcSubsurfaceDiamond
ContactDrawingTools.TaswcSubsurfaceBox = TaswcSubsurfaceBox
ContactDrawingTools.TaswcSurfaceDiamond = TaswcSurfaceDiamond
ContactDrawingTools.TaswcSurfaceBox = TaswcSurfaceBox
