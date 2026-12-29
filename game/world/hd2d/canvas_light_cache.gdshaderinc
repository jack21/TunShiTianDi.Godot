// 地面光照按地图坐标存入环形贴图。area_shift 把可见区域内的像素换到贴图上的位置。
uniform sampler2D light_cache : filter_nearest, repeat_disable;
uniform vec2 area_shift;

vec3 cached_light(ivec2 at) {
	ivec2 size = textureSize(light_cache, 0);
	ivec2 cell = clamp(at, ivec2(0), size - 1) + ivec2(area_shift);
	cell -= size * ivec2(greaterThanEqual(cell, size));
	return texelFetch(light_cache, cell, 0).rgb;
}
