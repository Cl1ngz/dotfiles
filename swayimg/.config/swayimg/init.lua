-- ===== Window size follows image =====
local MAX_W, MAX_H = 1600, 900
local MIN_W, MIN_H = 400, 400

swayimg.viewer.default_scale = "optimal"

local function fit_window()
	local img = swayimg.viewer.get_image()
	if not img or not img.width then
		return
	end
	local s = math.min(MAX_W / img.width, MAX_H / img.height, 1)
	local w = math.max(math.floor(img.width * s), MIN_W)
	local h = math.max(math.floor(img.height * s), MIN_H)
	swayimg.set_window_size(w, h)
end

swayimg.on_initialized(fit_window)
swayimg.viewer.on_image_change(fit_window)

-- ===== Scroll = zoom at mouse pointer, Ctrl+scroll = move =====
swayimg.viewer.on_scroll(function(kmods, horizontal, vertical)
	if kmods == "Ctrl" then
		local pos = swayimg.viewer.get_position()
		swayimg.viewer.set_abs_position(
			pos.x + math.floor((horizontal or 0) * 100),
			pos.y + math.floor((vertical or 0) * 100)
		)
	elseif vertical and vertical ~= 0 then
		local mouse = swayimg.get_mouse_pos()
		local scale = swayimg.viewer.scale * (0.85 ^ vertical)
		swayimg.viewer.set_abs_scale(scale, mouse.x, mouse.y)
	end
end)

-- ===== Fit / zoom keys =====
-- z = fit image to window, 0 = real size (100%)
swayimg.viewer.on_key("z", function()
	swayimg.viewer.set_fix_scale("fit")
end)
swayimg.viewer.on_key("0", function()
	swayimg.viewer.set_fix_scale("real")
end)

-- ===== Text overlay hidden (press t to show) =====
swayimg.text.visible = false

-- ===== imv-style keys =====
swayimg.viewer.on_key("q", function()
	swayimg.exit()
end)
swayimg.gallery.on_key("q", function()
	swayimg.exit()
end)
swayimg.viewer.on_key("space", function()
	swayimg.viewer.open("next")
end)
swayimg.viewer.on_key("n", function()
	swayimg.viewer.open("next")
end)
swayimg.viewer.on_key("p", function()
	swayimg.viewer.open("prev")
end)

-- ===== b = toggle black background behind transparent images =====
local black_bg = false -- true = black, false = chessboard

swayimg.viewer.on_key("b", function()
	black_bg = not black_bg
	if black_bg then
		swayimg.viewer.set_image_background(0xff222222)
	else
		swayimg.viewer.set_image_chessboard(20, 0xff333333, 0xff4c4c4c) -- chessboard
	end
end)
