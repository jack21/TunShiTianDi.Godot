// 空气透视、近处压暗和暗角只随屏幕位置缓慢变化，在顶点上计算。
uniform int card_rows = 0;
// 露天时画面上方的暖色空气光，室内为零。
uniform float air_light = 0.0;

void tone_at(vec2 pixel, float depth, out vec3 shade, out float haze) {
	float weight = min(lens.z * 4.0, 1.0);
	float foreground = smoothstep(0.55, 1.0, pixel.y / view_size.y);
	vec2 edge = pixel / view_size - 0.5;
	// 原暗角作用在线性光上，这里换成显示亮度的近似值。
	shade = mix(vec3(1.0), vec3(0.72, 0.79, 0.86), foreground * weight) * pow(max(0.0, 1.0 - 0.78 * dot(edge, edge)), 0.48);
	float air = max(0.0, 1.0 - depth * 1.78);
	haze = card_rows > 1 && lens.z > 0.12 ? air * air * 0.28 * weight : 0.0;
}

float lift_at(float y) {
	float up = max(0.0, 1.0 - y / view_size.y);
	return air_light * up * up;
}

vec3 toned(vec3 color, vec3 shade, float haze, float lift) {
	color = sqrt(color * color + vec3(1.0, 0.70, 0.40) * lift) * shade;
	return mix(color, vec3(0.95, 0.85, 0.74), haze * smoothstep(0.0, 0.18, length(color)));
}
