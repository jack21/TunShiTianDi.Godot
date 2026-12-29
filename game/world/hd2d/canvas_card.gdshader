shader_type canvas_item;
render_mode unshaded;

#include "res://game/world/hd2d/perspective.gdshaderinc"
#include "res://game/world/hd2d/canvas_tone.gdshaderinc"
#include "res://game/world/hd2d/canvas_light_cache.gdshaderinc"
#include "res://game/world/hd2d/canvas_height.gdshaderinc"

// 每格立面一张方片，按底边由远到近绘制。VERTEX 是区域内的原图像素，UV.x 是底边。
uniform vec2 ground_origin;

varying vec2 src;
varying flat float foot;
varying vec3 shade;
varying float haze;
varying float lift;

void vertex() {
	src = VERTEX;
	foot = UV.x;
	vec2 p = VERTEX - ground_origin;
	float base = foot - ground_origin.y;
	vec2 d = vec2((p.x - view_size.x * 0.5) * lens.x, (base - view_size.y * 0.5) * lens.y - (base - p.y) * lens.w);
	VERTEX = view_center() + d * depth_scale(base);
	vec3 near_shade;
	float air_haze;
	tone_at(VERTEX, base / view_size.y, near_shade, air_haze);
	shade = near_shade;
	haze = air_haze;
	lift = lift_at(VERTEX.y);
}

void fragment() {
	ivec2 at = ivec2(floor(src));
	float stamp = round(texelFetch(relief, at, 0).a * 255.0) - 1.0;
	if (stamp < 16.0 || abs((floor(float(at.y) / 16.0) + floor(stamp / 16.0)) * 16.0 - foot) > 0.25) discard;
	COLOR = vec4(toned(cached_light(at), shade, haze, lift), 1.0);
}
