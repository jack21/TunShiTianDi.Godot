shader_type canvas_item;
render_mode unshaded, blend_add;

#include "res://game/world/hd2d/sunbeams.gdshaderinc"

// 光束边缘柔和，在网格顶点上计算后叠加。
uniform vec2 view_size = vec2(256.0, 240.0);
uniform float seconds;
varying vec3 light;

void vertex() {
	light = sunbeams(VERTEX / view_size, view_size.x / view_size.y, seconds, false) * 1.48;
}

void fragment() {
	COLOR = vec4(light, 1.0);
}
