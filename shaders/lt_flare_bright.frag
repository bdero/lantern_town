uniform sampler2D src_tex;

uniform FlareBrightParams {
  vec4 texel_thresh; // xy: 1/srcSize, z: threshold (4.0), w: range (2.0)
} u;

in vec2 v_uv;
out vec4 frag_color;

vec3 BrightTap(vec2 off) {
  vec3 c = min(max(textureLod(src_tex, v_uv + off, 0.0).rgb, vec3(0.0)), vec3(256.0));
  float m = max(max(c.r, c.g), max(c.b, 1e-4));
  float x = max(m - u.texel_thresh.z, 0.0);
  return (c / m) * (x * u.texel_thresh.w / (x + u.texel_thresh.w));
}

void main() {
  vec2 t = u.texel_thresh.xy;
  vec3 s = BrightTap(t)
         + BrightTap(-t)
         + BrightTap(vec2(t.x, -t.y))
         + BrightTap(vec2(-t.x, t.y));
  frag_color = vec4(s * 0.25, 1.0);
}
