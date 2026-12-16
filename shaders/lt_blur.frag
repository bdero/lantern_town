uniform sampler2D src_tex;

uniform BlurParams {
  vec4 step_dir; // xy: step vector (1/w, 0) or (0, 1/h), zw: unused
} u;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec2 s = u.step_dir.xy;
  vec4 sum = textureLod(src_tex, v_uv, 0.0) * 0.22702;
  sum += (textureLod(src_tex, v_uv + s * 1.38461, 0.0)
        + textureLod(src_tex, v_uv - s * 1.38461, 0.0)) * 0.31624;
  sum += (textureLod(src_tex, v_uv + s * 3.23076, 0.0)
        + textureLod(src_tex, v_uv - s * 3.23076, 0.0)) * 0.07087;
  frag_color = sum;
}
