shader_type canvas_item;
render_mode unshaded, blend_disabled;

#include "res://game/world/hd2d/perspective.gdshaderinc"
#include "res://game/world/hd2d/canvas_tone.gdshaderinc"
#include "res://game/world/hd2d/canvas_light_cache.gdshaderinc"
#include "res://game/world/hd2d/canvas_height.gdshaderinc"

// 填充率低的设备使用。地面是一次透视变换，顶点带齐次坐标，片元只做一次除法。
uniform vec2 ground_origin;
uniform sampler2D ground_fill : filter_nearest, repeat_disable;

varying vec3 ground;
varying vec3 shade;
varying float haze;
varying float lift;
varying float row;

void vertex() {
	vec2 q = (VERTEX - view_center()) / view_size;
	float w = lens.y + lens.z * q.y;
	ground = vec3(view_size * (0.5 * w + vec2(q.x * lens.y / lens.x, q.y)) + ground_origin * w, w);
	vec3 near_shade;
	float air_haze;
	tone_at(VERTEX, (0.5 + q.y / w), near_shade, air_haze);
	shade = near_shade;
	haze = air_haze;
	lift = lift_at(VERTEX.y);
	row = VERTEX.y;
}

void fragment() {
	vec2 point = ground.xy / ground.z;
	ivec2 at = clamp(ivec2(floor(point)), ivec2(0), textureSize(relief, 0) - 1);
	float side = 1.0;
	if (card_rows > 0) {
		vec4 cell = texelFetch(relief, at, 0);
		float stamp = round(cell.a * 255.0) - 1.0;
		if (stamp >= 16.0) {
			int kind = int(round(cell.r * 255.0));
			if (kind == CITY_WALL || kind == WALL_WALK) {
				// 城门和折角的侧壁沿用同一砖行。
				float base = (floor(float(at.y) / 16.0) + floor(stamp / 16.0)) * 16.0 - ground_origin.y;
				float rise = ((base - view_size.y * 0.5) * lens.y - (row - view_center().y) / depth_scale(base)) / lens.w;
				at.y = int(floor(base - rise + ground_origin.y));
				side = 0.0;
			} else {
				// 立面移开后露出的地面，取色位置在换格时已查好。
				at += ivec2(round(texelFetch(ground_fill, at, 0).rg * 255.0)) - 128;
			}
		}
	}
	vec3 color = cached_light(at) * mix(vec3(0.66, 0.71, 0.79), vec3(1.0), side);
	COLOR = vec4(toned(color, shade, haze, lift), 1.0);
}
