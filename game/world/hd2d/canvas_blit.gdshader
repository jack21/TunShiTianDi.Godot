shader_type canvas_item;
render_mode unshaded, blend_disabled;

varying vec4 tint;

void vertex() {
	tint = COLOR;
}

void fragment() {
	COLOR = vec4(textureLod(TEXTURE, UV, 0.0).rgb * tint.rgb, 1.0);
}
