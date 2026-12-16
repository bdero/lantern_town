uniform HaloFragParams {
  vec4 glare_core; // x: haloStrength (0.1), y: haloCore (24.0), z: hdrCore (8.0), w: unused
} u;

in vec2 v_uv;
in vec3 v_color;
in vec4 v_params; // x: size, y: core flag

out vec4 frag_color;

void main() {
  float r = length(v_uv - 0.5) * 2.0;
  float a = max(exp(r * r * -5.0) - 0.0067, 0.0);
  float hs = v_params.x;
  float core = exp(r * r * (hs * hs * -11.0)) * v_params.y;
  vec3 col = v_color * (a + core * u.glare_core.y * u.glare_core.z) * u.glare_core.x;
  float op = min(a + core * min(u.glare_core.y, 1.0), 1.0);
  // Additive blend uses source color directly (`sourceColor = one`).
  frag_color = vec4(col * op, 0.0);
}
