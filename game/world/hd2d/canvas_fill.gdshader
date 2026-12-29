shader_type canvas_item;
render_mode unshaded, blend_disabled;

#include "res://game/world/hd2d/canvas_height.gdshaderinc"

// 与 canvas_projection 的补缝规则相同，只在换格时执行一次，记录取色位置的偏移。
uniform float middle;

bool open_ground(ivec2 p) {
	ivec2 size = textureSize(relief, 0);
	if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) return false;
	return round(texelFetch(relief, p, 0).a * 255.0) - 1.0 < 16.0;
}

ivec2 uncovered(ivec2 p) {
	int side = float(p.x) + 0.5 < middle ? 1 : -1;
	for (int d = 1; d <= 9; d++) {
		if (open_ground(p + ivec2(side * d, 0))) return ivec2(side * d, 0);
		if (open_ground(p - ivec2(0, d))) return ivec2(0, -d);
		if (open_ground(p + ivec2(side * d, -d))) return ivec2(side * d, -d);
		if (open_ground(p - ivec2(side * d, 0))) return ivec2(-side * d, 0);
	}
	return ivec2(0);
}

void fragment() {
	ivec2 p = ivec2(UV * vec2(textureSize(relief, 0)));
	ivec2 shift = open_ground(p) ? ivec2(0) : uncovered(p);
	COLOR = vec4((vec2(shift) + 128.0) / 255.0, 0.0, 1.0);
}
