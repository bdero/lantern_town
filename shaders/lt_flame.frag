uniform sampler2D noise_tex;

uniform FlameFragParams {
  vec4 time_hdr; // x: time, y: hdrFlame (4.0)
} u;

in vec2 v_uv;
in vec3 v_color;
in vec4 v_params; // x: size, y: glow, z: speed, w: phase

out vec4 frag_color;

void main() {
  float y = v_uv.y;
  float x = (v_uv.x - 0.5) * 2.0;
  float glow = v_params.y;
  float speed = v_params.z;
  float phase = v_params.w;
  float t = u.time_hdr.x * speed + phase * 7.3;

  float n1 = texture(noise_tex, vec2(x * 0.12 + phase, y * 0.3 - t * 0.5)).r - 0.5;
  float n2 = texture(noise_tex, vec2(x * 0.35 + phase * 2.1, y * 0.8 - t * 1.05)).g - 0.5;
  float sway = sin(t * 2.1) * 0.06 + n1 * 0.55 + n2 * 0.22;
  float xx = x + sway * y;
  float hgt = y / (n1 * 0.25 + 0.9);
  float w = min(pow(max(hgt, 0.0) / 0.22, 0.55), pow(max(1.0 - hgt, 0.0) / 0.78, 0.85)) * 0.42;
  float dd = abs(xx) / max(w, 0.001);
  float body = smoothstep(1.0, 0.25, dd) * step(hgt, 1.0);
  float core = smoothstep(0.7, 0.0, dd) * smoothstep(0.95, 0.25, hgt);

  vec3 outer = v_color * vec3(1.0, 0.55, 0.25);
  vec3 c = mix(outer, vec3(1.0, 0.86, 0.6), core);
  c = mix(vec3(0.06, 0.125, 0.45), c, smoothstep(0.02, 0.2, hgt));
  vec3 col = c * (body * glow * u.time_hdr.y);
  frag_color = vec4(col * body, 0.0);
}
